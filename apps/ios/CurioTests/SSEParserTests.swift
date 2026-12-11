import XCTest
@testable import Curio

final class SSEParserTests: XCTestCase {
    private func parse(_ chunks: [[UInt8]]) -> [SSEMessage] {
        var p = SSEParser()
        var out: [SSEMessage] = []
        for c in chunks { out += p.feed(c) }
        if let tail = p.finish() { out.append(tail) }
        return out
    }

    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testSingleEvent() {
        let out = parse([bytes("event: step\ndata: {\"text\":\"Drawing the river\"}\n\n")])
        XCTAssertEqual(out, [SSEMessage(event: "step", data: "{\"text\":\"Drawing the river\"}")])
    }

    func testDefaultEventNameIsMessage() {
        XCTAssertEqual(parse([bytes("data: hi\n\n")]).first?.event, "message")
    }

    func testEverySplitPointProducesSameEvents() {
        let stream = "event: job\ndata: {\"id\":\"j1\"}\n\n: keep-alive\n\nevent: meta\ndata: {\"title\":\"Fold\"}\n\nevent: progress\ndata: {\"chars\":120}\n\n"
        let full = parse([bytes(stream)])
        XCTAssertEqual(full.map(\.event), ["job", "meta", "progress"])
        let b = bytes(stream)
        for i in 1..<b.count {
            XCTAssertEqual(parse([Array(b[..<i]), Array(b[i...])]), full, "split at \(i)")
        }
    }

    func testByteAtATime() {
        let b = bytes("event: a\ndata: 1\n\nevent: b\ndata: 2\n\n")
        XCTAssertEqual(parse(b.map { [$0] }).map(\.data), ["1", "2"])
    }

    func testCRLFAndCROnly() {
        XCTAssertEqual(parse([bytes("event: a\r\ndata: 1\r\n\r\n")]).map(\.data), ["1"])
        XCTAssertEqual(parse([bytes("event: a\rdata: 2\r\r")]).map(\.data), ["2"])
        // \r at the end of one chunk, \n at the start of the next
        XCTAssertEqual(parse([bytes("event: a\r"), bytes("\ndata: 3\r"), bytes("\n\r"), bytes("\n")]).map(\.data), ["3"])
    }

    func testCommentsAndKeepAlivesIgnored() {
        let out = parse([bytes(": keep-alive\n\n:another\nevent: step\n: inline comment\ndata: x\n\n")])
        XCTAssertEqual(out, [SSEMessage(event: "step", data: "x")])
    }

    func testMultiLineData() {
        XCTAssertEqual(parse([bytes("data: line1\ndata: line2\ndata:\n\n")]).first?.data, "line1\nline2\n")
    }

    func testNoSpaceAfterColonAndIdField() {
        let out = parse([bytes("event:step\nid:42\ndata:{\"text\":\"x\"}\n\n")])
        XCTAssertEqual(out.first?.event, "step")
        XCTAssertEqual(out.first?.id, "42")
        XCTAssertEqual(out.first?.data, "{\"text\":\"x\"}")
    }

    func testUTF8SplitAcrossChunks() {
        let s = bytes("event: step\ndata: {\"text\":\"Pintando el río · 🌊\"}\n\n")
        // Split inside the 4-byte emoji and inside "í".
        let emoji = s.firstIndex(of: 0xF0)!
        let chunks = [Array(s[..<(emoji + 2)]), Array(s[(emoji + 2)...])]
        let out = parse(chunks)
        XCTAssertEqual(out.count, 1)
        if case .step(let text)? = out.first.flatMap(JobEvent.init) {
            XCTAssertEqual(text, "Pintando el río · 🌊")
        } else { XCTFail("not a step") }
    }

    func testTrailingEventWithoutBlankLineIsFlushedOnFinish() {
        XCTAssertEqual(parse([bytes("event: done\ndata: {}")]).map(\.event), ["done"])
    }

    func testEventWithoutDataIsNotDispatched() {
        XCTAssertTrue(parse([bytes("event: step\n\n")]).isEmpty)
    }

    // MARK: Typed events

    func testTypedEvents() throws {
        func ev(_ name: String, _ json: String) -> JobEvent? { JobEvent(SSEMessage(event: name, data: json)) }

        guard case .job(let id)? = ev("job", #"{"id":"abc"}"#) else { return XCTFail() }
        XCTAssertEqual(id, "abc")
        guard case .status(.writing)? = ev("status", #"{"phase":"writing"}"#) else { return XCTFail() }
        guard case .progress(let chars)? = ev("progress", #"{"chars":5120}"#) else { return XCTFail() }
        XCTAssertEqual(chars, 5120)
        guard case .meta(let meta)? = ev("meta", ##"{"title":"Fold","tagline":"Crease","kind":"toy","cover":{"palette":["#fff","#000","#f00"],"pattern":"rings","seed":18446744073709551615}}"##)
        else { return XCTFail() }
        XCTAssertEqual(meta.kind, .toy)
        XCTAssertEqual(meta.cover.seed.text, "18446744073709551615")
        guard case .done(let done)? = ev("done", #"{"html":"<!DOCTYPE html>","meta":{"title":"A","tagline":"","kind":"game","cover":{"palette":[],"pattern":"dots","seed":1}},"summary":"Faster","usage":{"inputTokens":1,"outputTokens":2}}"#)
        else { return XCTFail() }
        XCTAssertEqual(done.summary, "Faster")
        guard case .error(let f)? = ev("error", #"{"code":"quota","message":"Out of makes"}"#) else { return XCTFail() }
        XCTAssertEqual(f.code, .quota)
        guard case .error(let unknown)? = ev("error", #"{"code":"brand_new","message":"?"}"#) else { return XCTFail() }
        XCTAssertEqual(unknown.code, .unknown)
        XCTAssertNil(ev("mystery", "{}"))
        XCTAssertNil(ev("step", "not json"))
    }

    func testUnknownKindFallsBackToGame() throws {
        let meta = try JSONDecoder().decode(CurioMeta.self, from: Data(##"{"title":"X","tagline":"","kind":"widget","cover":{"palette":["#000"],"pattern":"dots","seed":"12"}}"##.utf8))
        XCTAssertEqual(meta.kind, .game)
        XCTAssertEqual(meta.cover.seed.text, "12")
    }
}
