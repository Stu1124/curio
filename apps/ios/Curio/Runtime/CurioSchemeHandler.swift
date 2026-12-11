import Foundation
import WebKit

/// Serves curios from disk on `curio-app://<uuid>/index.html`, so each curio is its own origin
/// (its own localStorage). Every response carries a CSP that forbids all network access.
final class CurioSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "curio-app"

    /// No network at all; inline code, data/blob media only.
    nonisolated static let contentSecurityPolicy =
        "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob:; style-src 'unsafe-inline'; " +
        "img-src data: blob:; media-src data: blob:; font-src data:; connect-src 'none'; worker-src blob:"

    struct Resource {
        var data: Data
        var mimeType = "text/html"
        /// DEBUG probes serve a control page without CSP to prove the header is what blocks.
        var applyCSP = true
    }

    /// (host, path) → resource. Host is lowercased.
    typealias Resolver = (_ host: String, _ path: String) -> Resource?

    private let resolve: Resolver

    init(resolve: @escaping Resolver) {
        self.resolve = resolve
    }

    nonisolated static func url(for id: UUID, take: Int? = nil) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = id.uuidString.lowercased()
        c.path = "/index.html"
        // The query changes per take so WebKit never serves a stale take; origin is unchanged.
        if let take { c.queryItems = [URLQueryItem(name: "take", value: String(take))] }
        return c.url!
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url
        let host = url?.host()?.lowercased() ?? ""
        let path = url?.path() ?? "/"
        guard let url, let resource = resolve(host, path) else {
            let notFound = HTTPURLResponse(url: url ?? URL(string: "\(Self.scheme)://invalid/")!, statusCode: 404,
                                           httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            task.didReceive(notFound)
            task.didReceive(Data("Not found".utf8))
            task.didFinish()
            return
        }
        var headers = [
            "Content-Type": "\(resource.mimeType); charset=utf-8",
            "Content-Length": String(resource.data.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        if resource.applyCSP { headers["Content-Security-Policy"] = Self.contentSecurityPolicy }
        // HTTPURLResponse (not URLResponse) — a plain URLResponse carries no headers, so no CSP.
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(resource.mimeType == "text/html" ? Self.prepareHTML(resource.data) : resource.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    /// Adds the enforced viewport meta when the document lacks one.
    nonisolated static func prepareHTML(_ data: Data) -> Data {
        guard var html = String(data: data, encoding: .utf8) else { return data }
        let lower = html.lowercased()
        guard !lower.contains("name=\"viewport\""), !lower.contains("name='viewport'"), !lower.contains("name=viewport") else { return data }
        let meta = #"<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">"#
        if let head = html.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            html.insert(contentsOf: meta, at: head.upperBound)
        } else {
            html = meta + html
        }
        return Data(html.utf8)
    }
}
