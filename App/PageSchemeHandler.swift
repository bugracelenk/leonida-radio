import Foundation
import WebKit

/// Serves the bundled `web` folder under `leonida://localhost/web/…`, so the screen is a normal web page (ES modules,
/// fonts, a CSP with 'self', localStorage) and no file URL exists. Nothing outside the folder is served.
///
/// No UIKit: a macOS harness loads pages through this same code.
final class PageSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "leonida"
    static let host = "localhost"
    static let startURL = URL(string: "\(scheme)://\(host)/web/index.html")!

    private static let prefix = "/web/"

    private let root: URL

    /// `root` is the folder served as `/web/`.
    init(root: URL) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        super.init()
    }

    static func isAppOrigin(_ url: URL) -> Bool {
        url.scheme == scheme && url.host == host && url.port == nil && url.user == nil
    }

    /// The file behind `url`, or nil when it is not one inside the folder.
    func file(for url: URL) -> URL? {
        guard Self.isAppOrigin(url) else { return nil }
        // `path` is percent-decoded, so an encoded ".." or "/" is judged like a plain one
        let path = url.path
        guard path.hasPrefix(Self.prefix), !path.contains("\\"), !path.contains("\0") else { return nil }
        let parts = path.dropFirst(Self.prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let file = parts.reduce(root) { $0.appendingPathComponent(String($1)) }.resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.path + "/") else { return nil }
        return file
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        // The files are small and read here, on the main thread, so a task cannot be stopped halfway.
        if task.request.httpMethod == "GET", let file = file(for: url), let data = try? Data(contentsOf: file) {
            respond(task, url: url, status: 200, type: Self.mimeType(for: file), data: data)
        } else {
            respond(task, url: url, status: 404, type: "text/plain; charset=utf-8", data: Data("Not found".utf8))
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func respond(_ task: WKURLSchemeTask, url: URL, status: Int, type: String, data: Data) {
        let headers = [
            "Content-Type": type,
            "Content-Length": String(data.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "txt": return "text/plain; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "ttf": return "font/ttf"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}
