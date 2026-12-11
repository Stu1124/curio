import Foundation
import Security

// MARK: - Device ID

/// A random per-install device id kept in the Keychain (survives reinstall on the same device).
enum DeviceID {
    private static let service = "com.aristu.curio.device"
    private static let account = "device-id"

    static let current: String = load() ?? create()

    private static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let id = String(data: data, encoding: .utf8), UUID(uuidString: id) != nil else { return nil }
        return id
    }

    private static func create() -> String {
        let id = UUID().uuidString.lowercased()
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(id.utf8),
        ]
        SecItemDelete(attrs as CFDictionary)
        SecItemAdd(attrs as CFDictionary, nil)
        return id
    }
}

// MARK: - Models

nonisolated struct Account: Codable, Equatable, Sendable {
    var tier: String
    /// nil = unlimited (Pro).
    var makesLeft: Int?
    var changesLeft: Int?
    /// Pro fair-use actions left today.
    var dailyLeft: Int?
    var resetsAt: String?

    init(tier: String, makesLeft: Int? = nil, changesLeft: Int? = nil, dailyLeft: Int? = nil, resetsAt: String? = nil) {
        self.tier = tier
        self.makesLeft = makesLeft
        self.changesLeft = changesLeft
        self.dailyLeft = dailyLeft
        self.resetsAt = resetsAt
    }

    var isPro: Bool { tier == "pro" }
}

nonisolated struct ShareResult: Codable, Sendable {
    var id: String
    var url: URL
}

nonisolated enum APIError: LocalizedError, Sendable {
    /// No connection / DNS / refused / timed out.
    case unreachable(String)
    /// Non-2xx with an optional typed failure from the body.
    case http(status: Int, failure: JobFailure?)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: "Can't reach Curio right now."
        case .http(_, let f?): f.message
        case .http(let status, nil): "The server answered \(status)."
        case .decoding: "Got an answer Curio couldn't read."
        }
    }

    var isNotFound: Bool { if case .http(404, _) = self { true } else { false } }

    var failure: JobFailure {
        switch self {
        case .unreachable: JobFailure(code: .unreachable, message: "Can't reach Curio right now.")
        case .http(_, let f?): f
        case .http(let status, nil): JobFailure(code: status == 404 ? .expired : .upstream, message: errorDescription ?? "")
        case .decoding(let m): JobFailure(code: .unknown, message: m)
        }
    }
}

// MARK: - Client

/// Talks to the Curio API (brief §4). Streams are parsed off the main actor.
@MainActor
final class APIClient {
    static let infoPlistBase: URL = {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CurioAPIBase") as? String ?? ""
        return URL(string: raw) ?? URL(string: "http://localhost:8787")!
    }()

    var baseURL: URL
    let deviceID: String
    /// x-curio-debug-tier (DEBUG builds only).
    var debugTier: String?
    /// Latest verified Pro transaction JWS → x-curio-entitlement.
    var entitlement: () -> String? = { nil }

    let session: URLSession

    init(baseURL: URL = APIClient.infoPlistBase, deviceID: String = DeviceID.current, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.deviceID = deviceID
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 45   // idle gap; the server sends keep-alives every 10s
            config.timeoutIntervalForResource = 15 * 60
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: Requests

    func request(_ path: String, method: String = "GET", json: (any Encodable)? = nil, accept: String = "application/json") -> URLRequest {
        var req = URLRequest(url: baseURL.appending(path: path))
        req.httpMethod = method
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(deviceID, forHTTPHeaderField: "x-curio-device")
        if let jws = entitlement() { req.setValue(jws, forHTTPHeaderField: "x-curio-entitlement") }
        #if DEBUG
        if let debugTier { req.setValue(debugTier, forHTTPHeaderField: "x-curio-debug-tier") }
        #endif
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONEncoder().encode(json)
        }
        return req
    }

    func makeRequest(prompt: String) -> URLRequest {
        struct Body: Encodable { var prompt: String }
        return request("v1/make", method: "POST", json: Body(prompt: prompt), accept: "text/event-stream")
    }

    func changeRequest(html: String, meta: CurioMeta, instruction: String, history: [String]) -> URLRequest {
        struct Body: Encodable { var html: String; var meta: CurioMeta; var instruction: String; var history: [String] }
        return request("v1/change", method: "POST",
                       json: Body(html: html, meta: meta, instruction: instruction, history: history),
                       accept: "text/event-stream")
    }

    func jobRequest(id: String) -> URLRequest {
        request("v1/jobs/\(id)", accept: "text/event-stream")
    }

    // MARK: JSON endpoints

    func account() async throws -> Account {
        try await json(request("v1/account"), as: Account.self)
    }

    /// Asks the server to stop a running job (aborted, never charged). Returns the job's status
    /// afterwards: "error" = stopped; "done" (or "running" while it lands) = it finished first and
    /// was charged, so the result should be kept.
    @discardableResult
    func cancelJob(id: String) async throws -> String? {
        nonisolated struct Reply: Decodable, Sendable { var ok: Bool?; var status: String? }
        return try await json(request("v1/jobs/\(id)/cancel", method: "POST"), as: Reply.self).status
    }

    /// Share link for the current take (Pro). A free account gets `.http(402, paywall)`.
    func share(html: String, meta: CurioMeta) async throws -> ShareResult {
        struct Body: Encodable { var html: String; var meta: CurioMeta }
        return try await json(request("v1/share", method: "POST", json: Body(html: html, meta: meta)), as: ShareResult.self)
    }

    private func json<T: Decodable & Sendable>(_ req: URLRequest, as: T.Type) async throws -> T {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: req) } catch { throw APIError.unreachable(error.localizedDescription) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw APIError.http(status: status, failure: Self.failure(from: data)) }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw APIError.decoding(error.localizedDescription) }
    }

    // MARK: SSE

    /// Opens an SSE request and yields typed events. Parsing happens off the main actor.
    func stream(_ request: URLRequest) -> AsyncThrowingStream<JobEvent, Error> {
        let session = session
        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var body = Data()
                        for try await b in bytes { body.append(b); if body.count > 64_000 { break } }
                        throw APIError.http(status: status, failure: APIClient.failure(from: body))
                    }
                    var parser = SSEParser()
                    for try await byte in bytes {
                        if let message = parser.feed(byte), let event = JobEvent(message) {
                            continuation.yield(event)
                        }
                    }
                    if let message = parser.finish(), let event = JobEvent(message) { continuation.yield(event) }
                    continuation.finish()
                } catch let error as APIError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: APIError.unreachable(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Reads a typed failure from an error body: an SSE stream with an `error` event (what the API
    /// sends for pre-job 4xx: paywall/quota/bad input), `{code,message}`, or `{error:{code,message}}`.
    nonisolated static func failure(from data: Data) -> JobFailure? {
        struct Wrapped: Decodable { var error: JobFailure }
        if let f = try? JSONDecoder().decode(JobFailure.self, from: data) { return f }
        if let w = try? JSONDecoder().decode(Wrapped.self, from: data) { return w.error }
        var parser = SSEParser()
        var messages = parser.feed(data)
        if let tail = parser.finish() { messages.append(tail) }
        for m in messages {
            if case .error(let f)? = JobEvent(m) { return f }
        }
        return nil
    }
}
