import XCTest
@testable import Curio

final class CurioStoreTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)")
        suite = "curio-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private let meta = CurioMeta(title: "Lantern Drift", tagline: "Steer a boat", kind: .game,
                                 cover: CoverSpec(palette: ["#10232b", "#f4ead5", "#f2a541"], pattern: "waves", seed: 4127))

    @MainActor private func makeStore() -> CurioStore { CurioStore(root: root, defaults: defaults) }

    @MainActor func testAddPersistsAndReloads() throws {
        let store = makeStore()
        let c = try store.add(meta: meta, html: "<html>one</html>", prompt: "a boat game")
        XCTAssertEqual(store.yours.map(\.id), [c.id])
        XCTAssertEqual(c.currentTake, 1)
        XCTAssertEqual(c.takes.count, 1)

        let reloaded = makeStore()
        let r = try XCTUnwrap(reloaded.curio(c.id))
        XCTAssertEqual(r.title, "Lantern Drift")
        XCTAssertEqual(r.cover, meta.cover)
        XCTAssertEqual(r.prompt, "a boat game")
        XCTAssertEqual(String(data: try reloaded.currentHTML(for: c.id), encoding: .utf8), "<html>one</html>")
        XCTAssertEqual(r.metaLine, "GAME")
    }

    @MainActor func testTakesRestoreAndHistory() throws {
        let store = makeStore()
        let c = try store.add(meta: meta, html: "v1", prompt: "p")
        var newMeta = meta
        newMeta.title = "Lantern Rush"
        let t2 = try store.addTake(to: c.id, html: "v2", meta: newMeta, summary: "Faster boat", instruction: "make it faster")
        let t3 = try store.addTake(to: c.id, html: "v3", meta: nil, summary: "Sound", instruction: "add sound")
        XCTAssertEqual([t2.n, t3.n], [2, 3])
        XCTAssertEqual(store.curio(c.id)?.title, "Lantern Rush")
        XCTAssertEqual(store.curio(c.id)?.metaLine, "GAME · TAKE 3")
        XCTAssertEqual(store.history(for: c.id), ["make it faster", "add sound"])

        try store.setCurrentTake(2, for: c.id)
        XCTAssertEqual(String(data: try store.currentHTML(for: c.id), encoding: .utf8), "v2")
        XCTAssertEqual(store.history(for: c.id), ["make it faster"])
        // A new take after a restore continues numbering from the highest.
        let t4 = try store.addTake(to: c.id, html: "v4", meta: nil, summary: "x", instruction: "y")
        XCTAssertEqual(t4.n, 4)
        // Restoring a take that doesn't exist is ignored.
        try store.setCurrentTake(99, for: c.id)
        XCTAssertEqual(makeStore().curio(c.id)?.currentTake, 4)
    }

    @MainActor func testRenameDuplicateDelete() throws {
        let store = makeStore()
        let c = try store.add(meta: meta, html: "v1", prompt: "p")
        try store.addTake(to: c.id, html: "v2", meta: nil, summary: "s", instruction: "i")
        try store.rename(c.id, to: "  Night River  ")
        XCTAssertEqual(store.curio(c.id)?.title, "Night River")
        try store.rename(c.id, to: "   ")
        XCTAssertEqual(store.curio(c.id)?.title, "Night River", "blank rename is ignored")

        let copy = try store.duplicate(c.id)
        XCTAssertNotEqual(copy.id, c.id)
        XCTAssertEqual(copy.title, "Night River copy")
        XCTAssertEqual(copy.cover.palette, c.cover.palette, "same palette")
        XCTAssertEqual(copy.cover.pattern, c.cover.pattern, "same pattern")
        XCTAssertNotEqual(copy.cover.seed, c.cover.seed, "new seed, so the copy doesn't look identical")
        XCTAssertEqual(copy.takes.count, 2)
        XCTAssertEqual(String(data: try store.html(for: copy.id, take: 1), encoding: .utf8), "v1")
        XCTAssertEqual(String(data: try store.currentHTML(for: copy.id), encoding: .utf8), "v2")

        var deleted: [UUID] = []
        store.onDelete = { deleted.append($0) }
        store.delete(c.id)
        XCTAssertNil(store.curio(c.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: c.id).path))
        XCTAssertEqual(deleted, [c.id])
        XCTAssertNotNil(makeStore().curio(copy.id))
        XCTAssertNil(makeStore().curio(c.id))
    }

    @MainActor func testThumbnailAndExport() throws {
        let store = makeStore()
        let c = try store.add(meta: meta, html: "<html>x</html>", prompt: "p")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        store.saveThumbnail(image, for: c.id, take: 1)
        XCTAssertEqual(makeStore().curio(c.id)?.takes.first?.hasThumb, true)
        XCTAssertNotNil(store.thumbnail(for: c.id, take: 1))

        let url = try store.exportHTML(c.id)
        XCTAssertEqual(url.lastPathComponent, "Lantern Drift.html")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "<html>x</html>")
        XCTAssertEqual(CurioStore.fileSafe("a/b:c?"), "abc")
    }

    @MainActor func testStartersSeedOnceRestoreAndStableIDs() throws {
        let starters = root.appending(path: "bundle-starters")
        for slug in ["alpha", "beta"] {
            let dir = starters.appending(path: slug)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "<html>\(slug)</html>".write(to: dir.appending(path: "index.html"), atomically: true, encoding: .utf8)
            // alpha uses the nested starter shape, beta the flat dev-fixture shape.
            let meta = ##""title":"\##(slug.capitalized)","tagline":"t","kind":"toy","cover":{"palette":["#fff","#000","#f00"],"pattern":"dots","seed":3}"##
            let json = slug == "alpha"
                ? ##"{"meta":{\##(meta)},"prompt":"p-alpha","createdAt":"2026-12-11T08:30:33.911Z"}"##
                : ##"{\##(meta),"prompt":"p-beta","createdAt":"2026-12-11T08:30:33.911Z"}"##
            try json.write(to: dir.appending(path: "curio.json"), atomically: true, encoding: .utf8)
        }
        let store = makeStore()
        XCTAssertEqual(store.seedStarters(from: starters), 2)
        XCTAssertEqual(store.starters.map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(store.starters.map(\.prompt), ["p-alpha", "p-beta"])
        XCTAssertEqual(store.starters.map(\.kind), [.toy, .toy])
        XCTAssertTrue(store.yours.isEmpty)
        XCTAssertEqual(store.starters.first?.id, CurioStore.starterID("alpha"))
        XCTAssertEqual(CurioStore.starterID("alpha"), CurioStore.starterID("alpha"))
        XCTAssertNotEqual(CurioStore.starterID("alpha"), CurioStore.starterID("beta"))

        store.delete(CurioStore.starterID("alpha"))
        XCTAssertEqual(makeStore().seedStarters(from: starters), 0, "deleted starters stay deleted")
        XCTAssertEqual(store.restoreStarters(from: starters), 1)
        XCTAssertEqual(store.restoreStarters(from: starters), 0, "restore is idempotent")
        XCTAssertEqual(store.starters.count, 2)
    }

    /// If the seeded-slugs list is lost while a starter is still on disk, re-seeding must not
    /// overwrite it (that would drop the person's takes on it).
    @MainActor func testReseedNeverClobbersAStarterOnDisk() throws {
        let starters = root.appending(path: "bundle-starters")
        let dir = starters.appending(path: "alpha")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "<html><body>bundled</body></html>".write(to: dir.appending(path: "index.html"), atomically: true, encoding: .utf8)
        try ##"{"meta":{"title":"Alpha","tagline":"t","kind":"toy","cover":{"palette":["#fff","#000","#f00"],"pattern":"dots","seed":3}},"prompt":"p"}"##
            .write(to: dir.appending(path: "curio.json"), atomically: true, encoding: .utf8)
        let store = makeStore()
        XCTAssertEqual(store.seedStarters(from: starters), 1)
        let id = CurioStore.starterID("alpha")
        try store.addTake(to: id, html: "<html><body>mine</body></html>", meta: nil, summary: "Mine", instruction: "make it mine")

        defaults.removeObject(forKey: "curio.seededStarterSlugs")
        let reopened = makeStore()
        XCTAssertEqual(reopened.seedStarters(from: starters), 0)
        XCTAssertEqual(reopened.curio(id)?.takes.count, 2)
        XCTAssertEqual(reopened.curio(id)?.currentTake, 2)
        XCTAssertEqual(String(data: try reopened.currentHTML(for: id), encoding: .utf8), "<html><body>mine</body></html>")
        XCTAssertEqual(defaults.stringArray(forKey: "curio.seededStarterSlugs"), ["alpha"])
    }

    @MainActor func testMigrationSafeDecoding() throws {
        // An older/minimal curio.json: only id and title.
        let id = UUID()
        let dir = root.appending(path: id.uuidString.lowercased())
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"id":"\#(id.uuidString)","title":"Old","takes":[{"n":1}]}"#.write(to: dir.appending(path: "curio.json"), atomically: true, encoding: .utf8)
        try "garbage".write(to: root.appending(path: "not-a-dir.json"), atomically: true, encoding: .utf8)
        let store = makeStore()
        let c = try XCTUnwrap(store.curio(id))
        XCTAssertEqual(c.title, "Old")
        XCTAssertEqual(c.kind, .game)
        XCTAssertEqual(c.currentTake, 1)
        XCTAssertEqual(c.schemaVersion, 1)
        XCTAssertFalse(c.isStarter)
    }

    @MainActor func testDeleteAll() throws {
        let store = makeStore()
        try store.add(meta: meta, html: "a", prompt: "p")
        try store.add(meta: meta, html: "b", prompt: "p")
        store.deleteAll()
        XCTAssertTrue(store.curios.isEmpty)
        XCTAssertTrue(makeStore().curios.isEmpty)
    }
}
