import Foundation

/// One server-sent event.
nonisolated struct SSEMessage: Equatable, Sendable {
    var event: String = "message"
    var data: String = ""
    var id: String?
}

/// Incremental SSE parser that works on raw bytes and splits on blank lines itself
/// (it does not rely on a line iterator yielding empty lines).
///
/// Handles `\n`, `\r\n` and `\r` line endings, comment lines (`: keep-alive`), multi-line `data:`,
/// and UTF-8 sequences split across chunks (lines are decoded only once complete).
nonisolated struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var lastWasCR = false
    private var event = ""
    private var data: [String] = []
    private var hasData = false
    private var id: String?

    init() {}

    /// Feeds bytes; returns every event completed by them.
    mutating func feed<S: Sequence>(_ bytes: S) -> [SSEMessage] where S.Element == UInt8 {
        var out: [SSEMessage] = []
        for b in bytes {
            if lastWasCR {
                lastWasCR = false
                if b == 0x0A { continue } // \r\n → already ended the line at \r
            }
            switch b {
            case 0x0D:
                lastWasCR = true
                if let m = endLine() { out.append(m) }
            case 0x0A:
                if let m = endLine() { out.append(m) }
            default:
                line.append(b)
            }
        }
        return out
    }

    mutating func feed(_ byte: UInt8) -> SSEMessage? {
        feed(CollectionOfOne(byte)).first
    }

    /// Call at end of stream: dispatches a trailing event that had no final blank line.
    mutating func finish() -> SSEMessage? {
        if !line.isEmpty { _ = endLine() }
        return dispatch()
    }

    private mutating func endLine() -> SSEMessage? {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty { return dispatch() }
        if line.first == 0x3A { return nil } // ":" comment / keep-alive
        let text = String(decoding: line, as: UTF8.self)
        let field: Substring, value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            var v = text[text.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(text)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value)); hasData = true
        case "id": id = String(value)
        default: break // "retry" and unknown fields are ignored
        }
        return nil
    }

    private mutating func dispatch() -> SSEMessage? {
        defer { event = ""; data = []; hasData = false }
        guard hasData else { return nil } // per spec, an event with no data is not dispatched
        return SSEMessage(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"), id: id)
    }
}

// MARK: - Typed job events (brief §4)

nonisolated enum JobPhase: String, Codable, Sendable { case thinking, writing, finishing }

nonisolated struct JobUsage: Codable, Hashable, Sendable {
    var inputTokens: Int?
    var outputTokens: Int?
}

nonisolated struct JobDone: Codable, Sendable {
    var html: String
    var meta: CurioMeta
    var summary: String?
    var usage: JobUsage?
    /// Changes only: "patch" | "full" | "patch-then-full".
    var mode: String?
}

nonisolated struct JobFailure: Codable, Hashable, Sendable, Error {
    enum Code: String, Codable, Sendable {
        case paywall, quota, refused, bad_request, upstream, too_large
        case unreachable, expired, cancelled, unknown

        init(from decoder: Decoder) throws {
            let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
            self = Code(rawValue: raw) ?? .unknown
        }
    }
    var code: Code
    var message: String
}

nonisolated enum JobEvent: Sendable {
    case job(id: String)
    case status(JobPhase)
    case meta(CurioMeta)
    case step(String)
    case progress(chars: Int)
    case done(JobDone)
    case error(JobFailure)

    /// Decodes a typed event; returns nil for unknown events or malformed payloads.
    init?(_ message: SSEMessage) {
        let data = Data(message.data.utf8)
        let d = JSONDecoder()
        func obj<T: Decodable>(_ t: T.Type) -> T? { try? d.decode(T.self, from: data) }
        struct ID: Decodable { var id: String }
        struct Status: Decodable { var phase: JobPhase }
        struct Step: Decodable { var text: String }
        struct Progress: Decodable { var chars: Int }
        switch message.event {
        case "job": guard let v = obj(ID.self) else { return nil }; self = .job(id: v.id)
        case "status": guard let v = obj(Status.self) else { return nil }; self = .status(v.phase)
        case "meta": guard let v = obj(CurioMeta.self) else { return nil }; self = .meta(v)
        case "step": guard let v = obj(Step.self) else { return nil }; self = .step(v.text)
        case "progress": guard let v = obj(Progress.self) else { return nil }; self = .progress(chars: v.chars)
        case "done": guard let v = obj(JobDone.self) else { return nil }; self = .done(v)
        case "error":
            self = .error(obj(JobFailure.self) ?? JobFailure(code: .unknown, message: "Something went wrong."))
        default: return nil
        }
    }
}
