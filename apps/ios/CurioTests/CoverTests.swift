import XCTest
import SwiftUI
@testable import Curio

/// cover.js in JavaScriptCore must match shared/cover/fixtures.json (written by node).
final class CoverTests: XCTestCase {
    private struct Fixtures: Decodable {
        var cases: [Case]
    }
    private struct Case: Decodable {
        var input: Input
        var rng: [String]
        var pattern: String
        var seed: String
        var bg: String
        var titleColor: String
        var layerCount: Int
        var primitiveCounts: [Int]
        var firstPrimitive: JSONValue
    }
    private struct Input: Decodable {
        var palette: [String]
        var pattern: String
        var seed: JSONValue
        var title: String
    }

    private func fixtures() throws -> [Case] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fixtures", withExtension: "json"))
        return try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: url)).cases
    }

    @MainActor func testFixturesMatchInJavaScriptCore() throws {
        let engine = CoverEngine()
        XCTAssertTrue(engine.isReady, "cover.js failed to load")
        for (i, c) in try fixtures().enumerated() {
            let seedJS = c.input.seed.jsLiteral
            let rng = engine.evaluate("(function(){var r=new CurioCover.SplitMix64(\(seedJS));var o=[];for(var i=0;i<5;i++)o.push(r.nextU64().toString());return o.join(',')})()")
            XCTAssertEqual(rng, c.rng.joined(separator: ","), "case \(i) rng")

            let inputJSON = String(data: try JSONSerialization.data(withJSONObject: [
                "palette": c.input.palette, "pattern": c.input.pattern, "title": c.input.title,
            ]), encoding: .utf8)!.dropLast() + ",\"seed\":\(seedJS)}"
            let json = try XCTUnwrap(engine.evaluate("JSON.stringify(CurioCover.generateCover(\(inputJSON)))"))
            let out = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
            XCTAssertEqual(out["pattern"] as? String, c.pattern, "case \(i)")
            XCTAssertEqual(out["seed"] as? String, c.seed, "case \(i)")
            XCTAssertEqual(out["bg"] as? String, c.bg, "case \(i)")
            XCTAssertEqual(out["titleColor"] as? String, c.titleColor, "case \(i)")
            let layers = out["layers"] as! [[String: Any]]
            XCTAssertEqual(layers.count, c.layerCount, "case \(i)")
            XCTAssertEqual(layers.map { ($0["items"] as! [Any]).count }, c.primitiveCounts, "case \(i)")
            let first = (layers[0]["items"] as! [Any])[0]
            XCTAssertTrue(JSONValue(any: first).isClose(to: c.firstPrimitive), "case \(i) first primitive \(first)")
        }
    }

    /// An independent Swift SplitMix64 agrees with the JS one (catches BigInt mistakes).
    func testNativeSplitMix64MatchesFixtures() throws {
        for c in try fixtures() {
            var state = UInt64(c.seed)!
            var out: [String] = []
            for _ in 0..<5 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                out.append(String(z ^ (z >> 31)))
            }
            XCTAssertEqual(out, c.rng)
        }
    }

    @MainActor func testEveryPatternRendersAndIsDeterministic() {
        let engine = CoverEngine()
        for pattern in CoverLabView.patterns {
            for seed in [0, 1, 42, 99_999] {
                let spec = CoverSpec(palette: ["#f3efe6", "#17150f", "#ff4d1c"], pattern: pattern, seed: CoverSeed(String(seed)))
                let a = engine.generateJSON(palette: spec.palette, pattern: pattern, seed: spec.seed.text)
                let b = engine.generateJSON(palette: spec.palette, pattern: pattern, seed: spec.seed.text)
                XCTAssertNotNil(a)
                XCTAssertEqual(a, b, "\(pattern) \(seed) deterministic")
                let prepared = engine.drawing(for: spec)
                XCTAssertEqual(prepared.pattern, pattern)
                XCTAssertGreaterThan(prepared.layers.reduce(0) { $0 + $1.items.count }, 0, "\(pattern) \(seed) drew nothing")
            }
        }
    }

    @MainActor func testBadInputIsNormalizedNotThrown() {
        let engine = CoverEngine()
        let p = engine.drawing(for: CoverSpec(palette: ["nope"], pattern: "SPIRALS", seed: CoverSeed("not a number")))
        XCTAssertTrue(CoverLabView.patterns.contains(p.pattern))
        XCTAssertFalse(p.layers.isEmpty)
    }

    /// Renders the cover lab sheet to /tmp for eyeballing the native renderer.
    @MainActor func testWriteNativeContactSheet() throws {
        let dir = URL(filePath: "/tmp/curio-covers")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, offset) in [("native-sheet-a.png", 0), ("native-sheet-b.png", 3)] {
            let view = CoverLabGrid(columns: 3, paletteOffset: offset)
                .padding(14).frame(width: 600).background(Theme.paper).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            try XCTUnwrap(image.pngData()).write(to: dir.appending(path: name))
        }
    }
}

/// Minimal JSON value for fixture comparison with a numeric tolerance.
enum JSONValue: Decodable, Equatable {
    case number(Double), string(String), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    init(any: Any) {
        switch any {
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): self = .bool(n.boolValue)
        case let n as NSNumber: self = .number(n.doubleValue)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map(JSONValue.init(any:)))
        case let o as [String: Any]: self = .object(o.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }

    /// The seed as a JS literal (numbers stay numbers, strings stay quoted).
    var jsLiteral: String {
        switch self {
        case .number(let d): d == d.rounded() && abs(d) < 1e18 ? String(Int64(d)) : String(d)
        case .string(let s): "\"\(s)\""
        default: "0"
        }
    }

    func isClose(to other: JSONValue, tolerance: Double = 0.02) -> Bool {
        switch (self, other) {
        case (.number(let a), .number(let b)): abs(a - b) <= tolerance
        case (.array(let a), .array(let b)): a.count == b.count && zip(a, b).allSatisfy { $0.isClose(to: $1, tolerance: tolerance) }
        case (.object(let a), .object(let b)): a.keys.sorted() == b.keys.sorted() && a.allSatisfy { k, v in b[k].map { v.isClose(to: $0, tolerance: tolerance) } ?? false }
        default: self == other
        }
    }
}
