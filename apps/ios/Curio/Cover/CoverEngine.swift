import SwiftUI
import JavaScriptCore
import os

// MARK: - Decoded drawing (the JSON contract from cover.js)

nonisolated struct CoverDrawing: Decodable, Sendable {
    var width: Double
    var height: Double
    var bg: String
    var titleColor: String
    var pattern: String
    var seed: String
    var layers: [CoverLayer]
}

nonisolated struct CoverLayer: Decodable, Sendable {
    var color: String
    var dx: Double
    var dy: Double
    var blend: String
    var clip: CoverPrimitive?
    var items: [CoverPrimitive]
}

nonisolated struct CoverPrimitive: Decodable, Sendable {
    var t: String
    var x, y, w, h: Double?
    var cx, cy, r: Double?
    var d: [PathCommand]?
    var lw: Double?
    var cap: String?
    var rule: String?
    var color: String?
}

/// `["C", x1, y1, x2, y2, x, y]`
nonisolated struct PathCommand: Decodable, Sendable {
    var op: String
    var args: [Double]

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        op = try c.decode(String.self)
        var a: [Double] = []
        while !c.isAtEnd { a.append(try c.decode(Double.self)) }
        args = a
    }
}

// MARK: - Prepared drawing (Paths built once, ready for Canvas)

struct PreparedCover {
    struct Item {
        var path: Path
        var stroke: StrokeStyle?
        var color: Color?
        var evenOdd: Bool
    }
    struct Layer {
        var color: Color
        var offset: CGSize
        var multiply: Bool
        var clip: Path?
        var items: [Item]
    }
    var size: CGSize
    var background: Color
    var titleColor: Color
    var layers: [Layer]
    var pattern: String

    static func fallback(_ spec: CoverSpec) -> PreparedCover {
        let bg = spec.palette.first.flatMap { Color(hexString: $0) } ?? Color(hex: 0xF3EFE6)
        return PreparedCover(size: CGSize(width: 300, height: 400), background: bg,
                             titleColor: Color(hex: 0x17150F), layers: [], pattern: spec.pattern)
    }
}

extension PreparedCover {
    init(_ d: CoverDrawing) {
        func color(_ s: String) -> Color { Color(hexString: s) ?? .black }
        func path(_ p: CoverPrimitive) -> Path {
            switch p.t {
            case "rect":
                return Path(CGRect(x: p.x ?? 0, y: p.y ?? 0, width: p.w ?? 0, height: p.h ?? 0))
            case "circle":
                let r = p.r ?? 0
                return Path(ellipseIn: CGRect(x: (p.cx ?? 0) - r, y: (p.cy ?? 0) - r, width: 2 * r, height: 2 * r))
            default:
                var path = Path()
                for c in p.d ?? [] {
                    let a = c.args
                    switch c.op {
                    case "M" where a.count >= 2: path.move(to: CGPoint(x: a[0], y: a[1]))
                    case "L" where a.count >= 2: path.addLine(to: CGPoint(x: a[0], y: a[1]))
                    case "C" where a.count >= 6:
                        path.addCurve(to: CGPoint(x: a[4], y: a[5]),
                                      control1: CGPoint(x: a[0], y: a[1]),
                                      control2: CGPoint(x: a[2], y: a[3]))
                    case "Q" where a.count >= 4:
                        path.addQuadCurve(to: CGPoint(x: a[2], y: a[3]), control: CGPoint(x: a[0], y: a[1]))
                    case "Z": path.closeSubpath()
                    default: break
                    }
                }
                return path
            }
        }
        func item(_ p: CoverPrimitive) -> Item {
            let stroke = p.lw.map { StrokeStyle(lineWidth: $0, lineCap: p.cap == "round" ? .round : .butt, lineJoin: .round) }
            return Item(path: path(p), stroke: stroke, color: p.color.map(color), evenOdd: p.rule == "evenodd")
        }
        size = CGSize(width: d.width, height: d.height)
        background = color(d.bg)
        titleColor = color(d.titleColor)
        pattern = d.pattern
        layers = d.layers.map { l in
            Layer(color: color(l.color), offset: CGSize(width: l.dx, height: l.dy),
                  multiply: l.blend == "multiply", clip: l.clip.map(path), items: l.items.map(item))
        }
    }
}

// MARK: - Engine

/// Runs shared/cover/cover.js in JavaScriptCore and caches prepared drawings by spec.
@MainActor
final class CoverEngine {
    static let shared = CoverEngine()

    private let log = Logger(subsystem: "com.aristu.curio", category: "cover")
    private let context: JSContext?
    private var cache: [CoverSpec: PreparedCover] = [:]

    init(bundle: Bundle = .main) {
        let ctx = JSContext()
        if let url = bundle.url(forResource: "cover", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            ctx?.exceptionHandler = { _, exception in
                Logger(subsystem: "com.aristu.curio", category: "cover")
                    .error("cover.js exception: \(exception?.toString() ?? "?", privacy: .public)")
            }
            ctx?.evaluateScript(source, withSourceURL: url)
        } else {
            log.error("cover.js missing from bundle")
        }
        context = ctx
    }

    var isReady: Bool { context?.objectForKeyedSubscript("CurioCover")?.isUndefined == false }

    /// Raw JSON from `CurioCover.generateCover(input)`. `input` is any JSON-encodable dictionary.
    func generateJSON(palette: [String], pattern: String, seed: String, title: String = "") -> String? {
        guard let context else { return nil }
        let input: [String: Any] = ["palette": palette, "pattern": pattern, "seed": seed, "title": title]
        guard let data = try? JSONSerialization.data(withJSONObject: input),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return context.evaluateScript("JSON.stringify(CurioCover.generateCover(\(json)))")?.toString()
    }

    /// Evaluates arbitrary JS in the cover context (tests use this to read RNG outputs).
    func evaluate(_ script: String) -> String? {
        context?.evaluateScript(script)?.toString()
    }

    func drawing(for spec: CoverSpec) -> PreparedCover {
        if let hit = cache[spec] { return hit }
        let prepared: PreparedCover
        if let json = generateJSON(palette: spec.palette, pattern: spec.pattern, seed: spec.seed.text),
           let data = json.data(using: .utf8),
           let drawing = try? JSONDecoder().decode(CoverDrawing.self, from: data) {
            prepared = PreparedCover(drawing)
        } else {
            log.error("cover generation failed for \(spec.pattern, privacy: .public)")
            prepared = .fallback(spec)
        }
        if cache.count > 400 { cache.removeAll(keepingCapacity: true) }
        cache[spec] = prepared
        return prepared
    }
}
