// Router.swift: the web emulator's routes (emulator.py), answered in Swift. One router for every door: the page
// inside the app (WebHost, scheme mixultra://) now, the local HTTP API on 127.0.0.1:8852 (LocalAPI, M5b).
import Foundation

struct Reply {
    var status: Int
    var type: String
    var body: Data

    static func json(_ status: Int, _ obj: Any) -> Reply {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
        return Reply(status: status, type: "application/json", body: data)
    }
}

final class Router {
    let emu: Emulator
    let web: URL

    init(emu: Emulator) {
        self.emu = emu
        web = Bundle.main.resourceURL!.appendingPathComponent("web")
    }

    private func file(_ name: String, _ type: String) -> Reply {
        guard let d = try? Data(contentsOf: web.appendingPathComponent(name)) else {
            return .json(404, ["error": "missing bundled file \(name)"])
        }
        return Reply(status: 200, type: type, body: d)
    }

    func handle(method: String, path: String, contentType: String?, body: Data?) -> Reply {
        let p = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        if method == "GET" || method == "HEAD" {
            switch p {
            case "/", "/index.html": return file("panel.html", "text/html; charset=utf-8")
            case "/favicon.png", "/favicon.ico": return file("favicon.png", "image/png")
            case "/face/01.jpeg", "/face/03.jpeg": return file(String(p.dropFirst()), "image/jpeg")
            case "/face/face.svg": return file("face/face.svg", "image/svg+xml")
            case "/controls": return .json(200, emu.controlsList())
            case "/state": return .json(200, emu.state())
            case "/layout":
                return .json(200, ["name": emu.table.name, "w": emu.table.w, "h": emu.table.h,
                                   "unknown": emu.unknownIds(), "port": emu.midi.name] as [String: Any])
            default:
                if p.hasPrefix("/face/") { return .json(404, ["error": "no such face '\(p.dropFirst(6))'"]) }
                return .json(404, ["error": "no such route \(p)"])
            }
        }
        guard method == "POST" else { return .json(405, ["error": "method \(method) not allowed"]) }
        guard ["/press", "/light", "/down", "/up", "/set", "/jog", "/deck", "/release_all"].contains(p) else { return .json(404, ["error": "no such route \(p)"]) }
        guard (contentType ?? "").contains("application/json") else {
            return .json(415, ["error": "send Content-Type: application/json"])
        }
        guard let body, body.count > 0, body.count <= 4096,
              let data = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .json(400, ["error": "body must be a JSON object (max 4 KB)"])
        }
        do {
            let id = data["id"]
            let ring = Emulator.bool(data["ring"]) ?? false
            var x: [String: Any]?
            switch p {
            case "/down": x = try emu.down(id)
            case "/up": x = try emu.up(id)
            case "/set": x = try emu.setValue(id, data["value"], ring: ring)
            case "/jog": x = try emu.jog(id, data["delta"], ring: ring)
            case "/deck": x = try emu.deck(data["deck"], data["action"], data["value"], holdMs: data["hold_ms"])
            case "/release_all": x = emu.releaseAll()
            default: break
            }
            if var r = x {
                r["ok"] = true
                if p != "/deck" && p != "/release_all" { r["id"] = id ?? NSNull() }
                return .json(200, r)
            }
            if p == "/press" {
                var r = try emu.press(id, holdMs: data["hold_ms"], value: data["value"],
                                      ring: Emulator.bool(data["ring"]) ?? false)
                r["ok"] = true
                r["id"] = id ?? NSNull()
                return .json(200, r)
            }
            guard data["on"] != nil else { throw EmuError.bad("\"on\" is required (true or false)") }
            try emu.light(id, data["on"])
            return .json(200, ["ok": true, "id": id ?? NSNull(), "on": data["on"]!] as [String: Any])
        } catch EmuError.notFound(let s) {
            return .json(404, ["error": s])
        } catch EmuError.bad(let s) {
            return .json(400, ["error": s])
        } catch EmuError.unsendable(let s) {
            return .json(409, ["error": s])
        } catch {
            return .json(500, ["error": "\(error)"])
        }
    }
}
