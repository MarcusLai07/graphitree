import Foundation
import WebKit

/// Serves the graph page and its script under a private scheme instead of a file URL.
/// WebKit treats a file page's own script as another origin and reports each of its errors only
/// as "Script error.", so the failure overlay couldn't say what broke; served this way it can.
final class CanvasPageServer: NSObject, WKURLSchemeHandler {
    static let scheme = "graphitree-canvas"
    static let pageURL = URL(string: "\(scheme)://canvas/graph.html")!

    /// The only files the page needs, with their types. Anything else is refused.
    private static let files = ["graph.html": "text/html", "graph.bundle.js": "text/javascript"]

    private let directory: URL

    /// `directory` holds the page and its script, which is the app's resources folder.
    init(directory: URL) {
        self.directory = directory
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url
        let name = url.map { String($0.path.drop { $0 == "/" }) } ?? ""
        guard let url, let type = Self.files[name],
              let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = ["Content-Type": "\(type); charset=utf-8", "Content-Length": String(data.count)]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
