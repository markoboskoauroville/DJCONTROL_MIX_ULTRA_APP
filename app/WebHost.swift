// WebHost.swift: the bundled face (web/panel.html + web/face/face.svg, the same files the web emulator serves) in a
// WKWebView. The bridge is a URL scheme: the page's own fetch("/press"), fetch("/state") ... land here and go to the
// Router, so the page runs unchanged in both shells (no second drawing of the panel, no second JS).
import AppKit
import WebKit

final class WebHost: NSObject, WKURLSchemeHandler {
    static let scheme = "mixultra"
    let router: Router
    let webView: WKWebView

    init(router: Router) {
        self.router = router
        let cfg = WKWebViewConfiguration()
        let proxy = SchemeProxy()
        cfg.setURLSchemeHandler(proxy, forURLScheme: WebHost.scheme)
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1400, height: 900), configuration: cfg)
        super.init()
        proxy.target = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.load(URLRequest(url: URL(string: "\(WebHost.scheme)://app/")!))
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let req = task.request
        guard let url = req.url else { task.didFailWithError(URLError(.badURL)); return }
        var body = req.httpBody
        if body == nil, let s = req.httpBodyStream { body = WebHost.readAll(s) }
        let r = router.handle(method: req.httpMethod ?? "GET", path: url.path.isEmpty ? "/" : url.path,
                              contentType: req.value(forHTTPHeaderField: "Content-Type"), body: body)
        let resp = HTTPURLResponse(url: url, statusCode: r.status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": r.type, "Content-Length": String(r.body.count),
                                                  "Cache-Control": "no-store"])!
        task.didReceive(resp)
        task.didReceive(r.body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func readAll(_ s: InputStream) -> Data {
        s.open(); defer { s.close() }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while s.hasBytesAvailable {
            let n = s.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            out.append(buf, count: n)
            if out.count > 65536 { break }
        }
        return out
    }
}

/// WKWebViewConfiguration keeps its scheme handler strongly; a weak hop avoids a cycle WebHost -> webView -> handler.
private final class SchemeProxy: NSObject, WKURLSchemeHandler {
    weak var target: WebHost?
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        if let target { target.webView(webView, start: task) } else { task.didFailWithError(URLError(.cancelled)) }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
