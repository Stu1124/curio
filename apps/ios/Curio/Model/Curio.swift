import Foundation

/// The kind the model infers for a curio.
nonisolated enum CurioKind: String, Codable, Sendable, CaseIterable {
    case game, toy, tool

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?.lowercased() ?? ""
        self = CurioKind(rawValue: raw) ?? .game
    }

    var label: String { rawValue.uppercased() }
}

/// A cover seed exactly as the model sent it. Seeds can exceed 2^53 or be strings,
/// so it is kept as decimal text and handed to cover.js as a string.
nonisolated struct CoverSeed: Codable, Hashable, Sendable, ExpressibleByIntegerLiteral {
    var text: String

    init(_ text: String) { self.text = text }
    init(integerLiteral value: Int64) { text = String(value) }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int64.self) { text = String(i) }
        else if let u = try? c.decode(UInt64.self) { text = String(u) }
        else if let d = try? c.decode(Double.self), d.isFinite { text = String(Int64(clamping: Int64(exactly: d.rounded(.towardZero)) ?? 0)) }
        else if let s = try? c.decode(String.self) { text = s }
        else { text = "0" }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let i = Int64(text) { try c.encode(i) } else { try c.encode(text) }
    }
}

/// Cover contract shared with the API and the web page (see shared/cover/cover.js).
nonisolated struct CoverSpec: Codable, Hashable, Sendable {
    var palette: [String]
    var pattern: String
    var seed: CoverSeed

    init(palette: [String], pattern: String, seed: CoverSeed) {
        self.palette = palette
        self.pattern = pattern
        self.seed = seed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        palette = (try? c.decode([String].self, forKey: .palette)) ?? []
        pattern = (try? c.decode(String.self, forKey: .pattern)) ?? ""
        seed = (try? c.decode(CoverSeed.self, forKey: .seed)) ?? CoverSeed("0")
    }

    static let placeholder = CoverSpec(palette: ["#f3efe6", "#17150f", "#ff4d1c"], pattern: "dots", seed: 1)
}

/// Title, tagline, kind and cover — what the model emits in `<curio-meta>` and the API sends in `meta`.
nonisolated struct CurioMeta: Codable, Hashable, Sendable {
    var title: String
    var tagline: String
    var kind: CurioKind
    var cover: CoverSpec

    init(title: String, tagline: String, kind: CurioKind, cover: CoverSpec) {
        self.title = title
        self.tagline = tagline
        self.kind = kind
        self.cover = cover
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        tagline = (try? c.decode(String.self, forKey: .tagline)) ?? ""
        kind = (try? c.decode(CurioKind.self, forKey: .kind)) ?? .game
        cover = (try? c.decode(CoverSpec.self, forKey: .cover)) ?? .placeholder
    }
}

/// One version of a curio's HTML. Takes are numbered from 1 and never renumbered.
nonisolated struct Take: Codable, Hashable, Sendable, Identifiable {
    var n: Int
    var summary: String
    var instruction: String?
    var createdAt: Date
    var hasThumb: Bool

    var id: Int { n }

    init(n: Int, summary: String, instruction: String? = nil, createdAt: Date = .now, hasThumb: Bool = false) {
        self.n = n
        self.summary = summary
        self.instruction = instruction
        self.createdAt = createdAt
        self.hasThumb = hasThumb
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = try c.decode(Int.self, forKey: .n)
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        instruction = try? c.decodeIfPresent(String.self, forKey: .instruction)
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? .distantPast
        hasThumb = (try? c.decode(Bool.self, forKey: .hasThumb)) ?? false
    }
}

/// A thing in the collection. Stored as `Curios/<id>/curio.json` next to `take-<n>.html` / `take-<n>.png`.
nonisolated struct Curio: Codable, Hashable, Sendable, Identifiable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var id: UUID
    var title: String
    var tagline: String
    var kind: CurioKind
    var cover: CoverSpec
    var prompt: String
    var createdAt: Date
    var updatedAt: Date
    var currentTake: Int
    var takes: [Take]
    var isStarter: Bool
    /// Folder name under `starters/` for starter curios (stable id source).
    var starterSlug: String?

    init(id: UUID = UUID(), meta: CurioMeta, prompt: String, takes: [Take], currentTake: Int,
         isStarter: Bool = false, starterSlug: String? = nil, createdAt: Date = .now) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        title = meta.title
        tagline = meta.tagline
        kind = meta.kind
        cover = meta.cover
        self.prompt = prompt
        self.createdAt = createdAt
        updatedAt = createdAt
        self.currentTake = currentTake
        self.takes = takes
        self.isStarter = isStarter
        self.starterSlug = starterSlug
    }

    /// Migration-safe decoding: every field but `id` has a default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        id = try c.decode(UUID.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        tagline = (try? c.decode(String.self, forKey: .tagline)) ?? ""
        kind = (try? c.decode(CurioKind.self, forKey: .kind)) ?? .game
        cover = (try? c.decode(CoverSpec.self, forKey: .cover)) ?? .placeholder
        prompt = (try? c.decode(String.self, forKey: .prompt)) ?? ""
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? .distantPast
        updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? createdAt
        takes = (try? c.decode([Take].self, forKey: .takes)) ?? []
        currentTake = (try? c.decode(Int.self, forKey: .currentTake)) ?? (takes.last?.n ?? 1)
        isStarter = (try? c.decode(Bool.self, forKey: .isStarter)) ?? false
        starterSlug = try? c.decodeIfPresent(String.self, forKey: .starterSlug)
    }

    var meta: CurioMeta { CurioMeta(title: title, tagline: tagline, kind: kind, cover: cover) }
    var current: Take? { takes.first { $0.n == currentTake } }
    var latestTakeNumber: Int { takes.map(\.n).max() ?? 0 }

    /// "GAME · TAKE 3" (take omitted for take 1).
    var metaLine: String {
        currentTake > 1 ? "\(kind.label) · TAKE \(currentTake)" : kind.label
    }
}
