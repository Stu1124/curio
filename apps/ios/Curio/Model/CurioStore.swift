import Foundation
import UIKit
import CryptoKit
import os

/// The collection on disk: `Application Support/Curios/<uuid>/{curio.json, take-<n>.html, take-<n>.png}`.
/// All writes are atomic; `curio.json` is written last so a crash never leaves metadata pointing at missing HTML.
@Observable
@MainActor
final class CurioStore {
    enum StoreError: LocalizedError {
        case notFound
        case missingHTML
        case invalidStarter(String)

        var errorDescription: String? {
            switch self {
            case .notFound: "That curio isn't in your collection anymore."
            case .missingHTML: "This take's file is missing."
            case .invalidStarter(let slug): "Starter \(slug) is malformed."
            }
        }
    }

    private(set) var curios: [Curio] = []
    let root: URL
    /// Called after a curio is deleted so the runtime can purge its web storage (origin = id).
    var onDelete: ((UUID) -> Void)?

    private let log = Logger(subsystem: "com.aristu.curio", category: "store")
    private let fm = FileManager.default
    private let defaults: UserDefaults
    private static let seededKey = "curio.seededStarterSlugs"

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = ISO8601DateFormatter.withFractional.date(from: s) ?? ISO8601DateFormatter().date(from: s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
        }
        return d
    }()

    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Curios", directoryHint: .isDirectory)
    }

    init(root: URL = CurioStore.defaultRoot, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    // MARK: Reading

    func load() {
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var loaded: [Curio] = []
        for dir in dirs where dir.hasDirectoryPath {
            let metaURL = dir.appending(path: "curio.json")
            guard let data = try? Data(contentsOf: metaURL) else { continue }
            do {
                loaded.append(try decoder.decode(Curio.self, from: data))
            } catch {
                log.error("Skipping unreadable \(metaURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        curios = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    /// User-made curios, newest first.
    var yours: [Curio] { curios.filter { !$0.isStarter } }
    /// Starters, in bundle order (by slug).
    var starters: [Curio] { curios.filter(\.isStarter).sorted { ($0.starterSlug ?? "") < ($1.starterSlug ?? "") } }

    func curio(_ id: UUID) -> Curio? { curios.first { $0.id == id } }

    func directory(for id: UUID) -> URL { root.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory) }
    func htmlURL(for id: UUID, take: Int) -> URL { directory(for: id).appending(path: "take-\(take).html") }
    func thumbURL(for id: UUID, take: Int) -> URL { directory(for: id).appending(path: "take-\(take).png") }

    /// HTML of the curio's current take (what the runtime serves).
    func currentHTML(for id: UUID) throws -> Data {
        guard let c = curio(id) else { throw StoreError.notFound }
        return try html(for: id, take: c.currentTake)
    }

    func html(for id: UUID, take: Int) throws -> Data {
        do { return try Data(contentsOf: htmlURL(for: id, take: take)) } catch { throw StoreError.missingHTML }
    }

    func thumbnail(for id: UUID, take: Int) -> UIImage? {
        UIImage(contentsOfFile: thumbURL(for: id, take: take).path)
    }

    /// Instructions of the takes up to the current one, oldest first (the API's `history`).
    func history(for id: UUID) -> [String] {
        guard let c = curio(id) else { return [] }
        return c.takes.filter { $0.n <= c.currentTake }.compactMap(\.instruction)
    }

    // MARK: Writing

    /// Adds a new curio with take 1.
    @discardableResult
    func add(meta: CurioMeta, html: String, prompt: String, summary: String? = nil,
             id: UUID = UUID(), isStarter: Bool = false, starterSlug: String? = nil, createdAt: Date = .now) throws -> Curio {
        let take = Take(n: 1, summary: summary ?? "First take", createdAt: createdAt)
        let curio = Curio(id: id, meta: meta, prompt: prompt, takes: [take], currentTake: 1,
                          isStarter: isStarter, starterSlug: starterSlug, createdAt: createdAt)
        try fm.createDirectory(at: directory(for: id), withIntermediateDirectories: true)
        try Data(html.utf8).write(to: htmlURL(for: id, take: 1), options: .atomic)
        try persist(curio)
        upsert(curio)
        return curio
    }

    /// Appends a take and makes it current. Meta (title/cover) follows the new take.
    @discardableResult
    func addTake(to id: UUID, html: String, meta: CurioMeta?, summary: String, instruction: String?) throws -> Take {
        guard var c = curio(id) else { throw StoreError.notFound }
        let n = c.latestTakeNumber + 1
        try Data(html.utf8).write(to: htmlURL(for: id, take: n), options: .atomic)
        let take = Take(n: n, summary: summary, instruction: instruction)
        c.takes.append(take)
        c.currentTake = n
        if let meta {
            c.title = meta.title
            c.tagline = meta.tagline
            c.kind = meta.kind
            c.cover = meta.cover
        }
        c.updatedAt = .now
        try persist(c)
        upsert(c)
        return take
    }

    /// Switches the current take (restore). Creates no new version.
    func setCurrentTake(_ n: Int, for id: UUID) throws {
        guard var c = curio(id) else { throw StoreError.notFound }
        guard c.takes.contains(where: { $0.n == n }) else { return }
        c.currentTake = n
        c.updatedAt = .now
        try persist(c)
        upsert(c)
    }

    func rename(_ id: UUID, to title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var c = curio(id) else { return }
        c.title = String(trimmed.prefix(60))
        c.updatedAt = .now
        try persist(c)
        upsert(c)
    }

    /// Copies every take into a new curio in "Yours". Web storage is not copied (new origin).
    @discardableResult
    func duplicate(_ id: UUID) throws -> Curio {
        guard let src = curio(id) else { throw StoreError.notFound }
        var copy = src
        copy.id = UUID()
        copy.title = Self.copyTitle(src.title)
        // Same palette and pattern, new composition: the copy shouldn't look identical on the shelf.
        copy.cover.seed = CoverSeed(String(Int64.random(in: 1...2_147_483_647)))
        copy.isStarter = false
        copy.starterSlug = nil
        copy.createdAt = .now
        copy.updatedAt = .now
        let from = directory(for: src.id), to = directory(for: copy.id)
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for file in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent != "curio.json" {
            try fm.copyItem(at: file, to: to.appending(path: file.lastPathComponent))
        }
        try persist(copy)
        upsert(copy)
        return copy
    }

    func delete(_ id: UUID) {
        try? fm.removeItem(at: directory(for: id))
        curios.removeAll { $0.id == id }
        onDelete?(id)
    }

    /// Removes everything (DEBUG "clear all data" and `-resetState`).
    func deleteAll() {
        let ids = curios.map(\.id)
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        curios = []
        defaults.removeObject(forKey: Self.seededKey)
        ids.forEach { onDelete?($0) }
    }

    /// Saves a PNG thumbnail for a take (captured from the running game).
    func saveThumbnail(_ image: UIImage, for id: UUID, take: Int) {
        guard var c = curio(id), let idx = c.takes.firstIndex(where: { $0.n == take }),
              let data = image.pngData() else { return }
        do {
            try data.write(to: thumbURL(for: id, take: take), options: .atomic)
            c.takes[idx].hasThumb = true
            try persist(c)
            upsert(c)
        } catch {
            log.error("thumbnail save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes the current take to a temp file named after the curio, for the share sheet.
    func exportHTML(_ id: UUID) throws -> URL {
        guard let c = curio(id) else { throw StoreError.notFound }
        let data = try currentHTML(for: id)
        let dir = fm.temporaryDirectory.appending(path: "export-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "\(Self.fileSafe(c.title)).html")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: Starters

    /// Seeds bundled starters not seeded before (so deleted starters stay deleted).
    /// Returns the number added.
    @discardableResult
    func seedStarters(from folder: URL?) -> Int {
        guard let folder else { return 0 }
        var seeded = Set(defaults.stringArray(forKey: Self.seededKey) ?? [])
        var added = 0
        for (slug, dir) in Self.starterFolders(in: folder) where !seeded.contains(slug) {
            // Already on disk (the seeded list was lost, e.g. defaults reset): never overwrite it —
            // that would drop the person's takes and saved progress on that starter.
            if curio(Self.starterID(slug)) == nil, (try? addStarter(slug: slug, dir: dir)) != nil { added += 1 }
            seeded.insert(slug)
        }
        defaults.set(Array(seeded).sorted(), forKey: Self.seededKey)
        return added
    }

    /// "Restore starter curios": re-adds any starter that was deleted. Returns the number restored.
    @discardableResult
    func restoreStarters(from folder: URL?) -> Int {
        guard let folder else { return 0 }
        var added = 0
        for (slug, dir) in Self.starterFolders(in: folder) where curio(Self.starterID(slug)) == nil {
            if (try? addStarter(slug: slug, dir: dir)) != nil { added += 1 }
        }
        return added
    }

    private func addStarter(slug: String, dir: URL) throws {
        let bundled = try Self.readBundledCurio(dir)
        try add(meta: bundled.meta, html: bundled.html, prompt: bundled.prompt, summary: "First take",
                id: Self.starterID(slug), isStarter: true, starterSlug: slug, createdAt: bundled.createdAt)
    }

    /// Reads `<dir>/{curio.json, index.html}`. Accepts both shapes: starters nest the meta
    /// (`{"meta":{title,…,cover},"prompt","createdAt"}`), dev fixtures keep it flat. Nested wins.
    static func readBundledCurio(_ dir: URL) throws -> (meta: CurioMeta, html: String, prompt: String, createdAt: Date) {
        let data = try Data(contentsOf: dir.appending(path: "curio.json"))
        let html = try String(contentsOf: dir.appending(path: "index.html"), encoding: .utf8)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StoreError.invalidStarter(dir.lastPathComponent)
        }
        let metaObject = (obj["meta"] as? [String: Any]) ?? obj
        guard metaObject["title"] is String else { throw StoreError.invalidStarter(dir.lastPathComponent) }
        let meta = try JSONDecoder().decode(CurioMeta.self, from: JSONSerialization.data(withJSONObject: metaObject))
        let prompt = obj["prompt"] as? String ?? ""
        let created = (obj["createdAt"] as? String).flatMap {
            ISO8601DateFormatter.withFractional.date(from: $0) ?? ISO8601DateFormatter().date(from: $0)
        } ?? .now
        return (meta, html, prompt, created)
    }

    static func starterFolders(in folder: URL) -> [(String, URL)] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return dirs
            .filter { fm.fileExists(atPath: $0.appending(path: "index.html").path) && fm.fileExists(atPath: $0.appending(path: "curio.json").path) }
            .map { ($0.lastPathComponent, $0) }
            .sorted { $0.0 < $1.0 }
    }

    /// Stable id derived from the starter's slug, so restore is idempotent and saved scores survive.
    static func starterID(_ slug: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("curio-starter:\(slug)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5-style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    // MARK: Private

    private func persist(_ curio: Curio) throws {
        try fm.createDirectory(at: directory(for: curio.id), withIntermediateDirectories: true)
        try encoder.encode(curio).write(to: directory(for: curio.id).appending(path: "curio.json"), options: .atomic)
    }

    private func upsert(_ curio: Curio) {
        if let i = curios.firstIndex(where: { $0.id == curio.id }) {
            curios[i] = curio
        } else {
            curios.append(curio)
            curios.sort { $0.createdAt > $1.createdAt }
        }
    }

    static func copyTitle(_ title: String) -> String {
        title.hasSuffix(" copy") ? title : "\(title) copy"
    }

    static func fileSafe(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines)
        let cleaned = title.components(separatedBy: bad).joined().trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Curio" : cleaned
    }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
