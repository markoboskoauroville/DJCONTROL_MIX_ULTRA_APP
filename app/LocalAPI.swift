// LocalAPI.swift: the app's HTTP door on 127.0.0.1:8852, loopback only (M5b). Same routes as the web emulator on
// :8851 (GET / /controls /state /layout, POST /press /light), answered by the SAME Router the window uses, so a script
// drives either device by port: tools/mixultra_api.py --port 8852 press "A play".
// Listener and request reader copied from AI_STUDIO_PRIVATE/app/LocalAPI.swift; no token here (the web emulator has
// none either), but the Host header must be 127.0.0.1 or localhost like emulator.py _host_ok (blocks DNS rebinding).
import Foundation
import Network

final class LocalAPI {
    static let port: UInt16 = 8852
    let router: Router
    var listener: NWListener?

    init(router: Router) { self.router = router }

    func start() {
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: LocalAPI.port)!)
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { s in if case .failed(let e) = s { NSLog("[LocalAPI] failed: \(e)") } }
            l.start(queue: .global(qos: .userInitiated))
            listener = l
        } catch { NSLog("[LocalAPI] cannot listen on \(LocalAPI.port): \(error)") }
    }

    func stop() { listener?.cancel() }

    private func accept(_ c: NWConnection) {
        c.start(queue: .global(qos: .userInitiated))
        read(c, Data())
    }

    private func header(_ lines: [Substring], _ name: String) -> String? {
        let key = name.lowercased() + ":"
        return lines.first { $0.lowercased().hasPrefix(key) }
            .map { $0.dropFirst(key.count).trimmingCharacters(in: .whitespaces) }
    }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] d, _, done, err in
            guard let self else { return }
            var b = buf
            if let d { b.append(d) }
            if b.count > 64 * 1024 { self.send(c, .json(413, ["error": "request too large"]), head: false); return }
            if let r = b.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: b[..<r.lowerBound], as: UTF8.self)
                let lines = head.split(separator: "\r\n")
                let len = header(lines, "Content-Length").flatMap { Int($0) } ?? 0
                let body = b[r.upperBound...]
                if body.count >= len {
                    let parts = (lines.first ?? "").split(separator: " ")
                    let method = parts.count > 0 ? String(parts[0]) : "GET"
                    let path = parts.count > 1 ? String(parts[1]) : "/"
                    var host = header(lines, "Host") ?? ""
                    if let i = host.lastIndex(of: ":"), !host.hasSuffix("]") { host = String(host[..<i]) }
                    host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    guard host == "127.0.0.1" || host == "localhost" else {
                        self.send(c, .json(403, ["error": "forbidden: use 127.0.0.1 or localhost"]), head: false); return
                    }
                    let ctype = header(lines, "Content-Type")
                    let data = Data(body.prefix(len))
                    DispatchQueue.main.async {      // the Emulator lives on the main thread, as for the window
                        let reply = self.router.handle(method: method, path: path, contentType: ctype,
                                                       body: data.isEmpty ? nil : data)
                        self.send(c, reply, head: method == "HEAD")
                    }
                    return
                }
            }
            if done || err != nil { c.cancel(); return }
            self.read(c, b)
        }
    }

    private func send(_ c: NWConnection, _ r: Reply, head: Bool) {
        let text = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                    409: "Conflict", 413: "Payload Too Large", 415: "Unsupported Media Type"][r.status] ?? "Error"
        let h = "HTTP/1.1 \(r.status) \(text)\r\nContent-Type: \(r.type)\r\nContent-Length: \(r.body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        var out = Data(h.utf8)
        if !head { out.append(r.body) }
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
