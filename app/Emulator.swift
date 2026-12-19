// Emulator.swift: the control table, the panel lights and the press logic: a line-for-line port of the web
// emulator's core.py (MIX_ULTRA_EMULATOR), so both devices behave the same. The MIDI numbers are not worked out
// here: tools/export_table.py writes web/table.json from the web emulator's own midimap.py (one source of truth).
import Foundation

struct MidiInfo: Codable {
    var known: Bool
    var source: String?
    var channel: Int?         // 0-based
    var note_channel: Int?
    var note: Int?
    var cc: Int?
    var lsb: Int?
    var cc_ring: Int?
}

struct Control: Codable {
    let id: String
    let label: String
    let shape: String
    let x: Double, y: Double, w: Double, h: Double
    let midi: MidiInfo
}

struct Table: Codable {
    let name: String
    let w: Double
    let h: Double
    let controls: [Control]

    static func load() -> Table {
        guard let url = Bundle.main.url(forResource: "table", withExtension: "json", subdirectory: "web"),
              let data = try? Data(contentsOf: url),
              let t = try? JSONDecoder().decode(Table.self, from: data) else {
            NSLog("[Emulator] web/table.json missing or unreadable")
            return Table(name: APP_NAME, w: 0, h: 0, controls: [])
        }
        return t
    }
}

enum EmuError: Error {
    case notFound(String), bad(String), unsendable(String)
}

final class Emulator {
    static let echoWindow = 0.25      // s: an inbound identical to our own send inside this window is our echo
    static let inLight = 0.4          // s a knob/fader CC flashes on the panel
    static let inHold = 5.0           // s cap for a held inbound note (cleared by its note_off)

    let table: Table
    let midi: Midi
    let release: MidiMsg.Kind = .noteOff
    private let lock = NSRecursiveLock()
    private let byId: [String: Control]
    private var manual: [String: Bool] = [:]
    private var until: [String: Double] = [:]
    private var log: [[String: Any]] = []
    private var held: Set<Int> = []                // channel << 8 | note
    private var sentRecent: [String: Double] = [:]
    private var inMap: [Int: String] = [:]         // channel << 8 | number -> id
    private var closed = false
    private let timers = DispatchQueue(label: "emulator.release")
    var listen: [String] = []

    init(table: Table, midi: Midi) {
        self.table = table
        self.midi = midi
        var b: [String: Control] = [:]
        for c in table.controls where b[c.id] == nil { b[c.id] = c }
        byId = b
        for c in table.controls where c.midi.known {     // first id wins a clash, as in core.py
            let m = c.midi
            if let n = m.note, let ch = m.note_channel ?? m.channel, inMap[ch << 8 | n] == nil { inMap[ch << 8 | n] = c.id }
            if let ch = m.channel {
                for k in [m.cc, m.lsb] { if let k, inMap[ch << 8 | k] == nil { inMap[ch << 8 | k] = c.id } }
            }
        }
    }

    private func now() -> Double { ProcessInfo.processInfo.systemUptime }

    private static let clockFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    private func addLog(_ e: [String: Any]) {
        log.append(e)
        if log.count > 60 { log.removeFirst(log.count - 60) }
    }

    // ---- descriptions
    func describe(_ c: Control) -> [String: Any] {
        var d: [String: Any] = ["id": c.id, "label": c.label, "shape": c.shape, "x": c.x, "y": c.y, "w": c.w, "h": c.h,
                                "known": c.midi.known, "lit": isLit(c.id)]
        if c.midi.known, let ch = c.midi.channel {
            d["channel"] = ch + 1
            if let v = c.midi.note { d["note"] = v }
            if let v = c.midi.cc { d["cc"] = v }
            if let v = c.midi.lsb { d["lsb"] = v }
            if let v = c.midi.cc_ring { d["cc_ring"] = v }
            d["source"] = c.midi.source ?? ""
        }
        return d
    }

    func controlsList() -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return table.controls.map(describe)
    }

    func unknownIds() -> [String] { table.controls.filter { !$0.midi.known }.map(\.id) }

    func isLit(_ id: String) -> Bool { (manual[id] ?? false) || now() < (until[id] ?? 0) }

    func state() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return ["lit": table.controls.map(\.id).filter(isLit), "messages": Array(log.suffix(30)),
                "port": midi.name, "listen": midi.listening]
    }

    // ---- sending
    private func send(_ id: String, _ kind: MidiMsg.Kind, _ ch: Int, _ num: Int, _ val: Int) {
        let key = ch << 8 | num
        if kind == .noteOff || (kind == .noteOn && val == 0) { held.remove(key) } else if kind == .noteOn { held.insert(key) }
        let t = now()
        sentRecent["\(kind.rawValue)|\(ch)|\(num)|\(val)"] = t
        if sentRecent.count > 512 { sentRecent = sentRecent.filter { t - $0.value < Emulator.echoWindow } }
        midi.send(MidiMsg(kind: kind, channel: ch, number: num, value: val))
        addLog(["time": Emulator.clockFmt.string(from: Date()), "id": id, "type": kind.rawValue,
                "channel": ch + 1, "number": num, "value": val])
    }

    private func get(_ id: Any?) throws -> Control {
        guard let s = id as? String, let c = byId[s] else {
            let shown = id.map { "'" + String(describing: $0) + "'" } ?? "None"
            throw EmuError.notFound("unknown control id " + shown + "; GET /controls lists the valid ids")
        }
        return c
    }

    func light(_ id: Any?, _ on: Any?) throws {
        lock.lock(); defer { lock.unlock() }
        let c = try get(id)
        guard let b = Emulator.bool(on) else { throw EmuError.bad("\"on\" must be true or false") }
        manual[c.id] = b
        if !b { until[c.id] = 0 }
    }

    func press(_ id: Any?, holdMs: Any?, value: Any?, ring: Bool) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let c = try get(id)
        if closed { throw EmuError.unsendable("emulator is closed") }
        let hold: Double
        if holdMs == nil || holdMs is NSNull { hold = 120 } else {
            guard let n = holdMs as? NSNumber, !Emulator.isBool(n), (0...10000).contains(n.doubleValue) else {
                throw EmuError.bad("\"hold_ms\" must be a number from 0 to 10000")
            }
            hold = n.doubleValue
        }
        let m = c.midi
        guard m.known, let chan = m.channel else {
            throw EmuError.unsendable("control '\(c.id)' has no known MIDI number in the layout/capture; nothing sent")
        }
        if let value, !(value is NSNull) {
            guard let n = value as? NSNumber, !Emulator.isBool(n), n.doubleValue == n.doubleValue.rounded(),
                  (0...127).contains(n.intValue) else { throw EmuError.bad("\"value\" must be an integer 0-127") }
            guard let num = ring ? m.cc_ring : m.cc else {
                throw EmuError.unsendable("control '\(c.id)' has no CC number; press it without \"value\"")
            }
            send(c.id, .cc, chan, num, n.intValue)
            litFor(c.id, hold)
            return ["sent": "control_change", "channel": chan + 1, "number": num, "value": n.intValue]
        }
        guard let note = m.note else {
            let ccText = m.cc.map { String($0) } ?? "None"
            throw EmuError.bad("control '\(c.id)' is a knob/fader/wheel: send \"value\" 0-127 (CC " + ccText + ")")
        }
        let ch = m.note_channel ?? chan
        send(c.id, .noteOn, ch, note, 127)
        litFor(c.id, hold)
        let cid = c.id
        timers.asyncAfter(deadline: .now() + hold / 1000) { [weak self] in self?.releaseNote(cid, ch, note) }
        return ["sent": "note_on", "channel": ch + 1, "number": note, "value": 127]
    }

    private func litFor(_ id: String, _ holdMs: Double) {
        until[id] = max(until[id] ?? 0, now() + holdMs / 1000)
    }

    private func releaseNote(_ id: String, _ ch: Int, _ note: Int) {
        lock.lock(); defer { lock.unlock() }
        if closed { return }
        send(id, release, ch, note, 0)
    }

    // ---- receiving: presses and lights that arrive from outside (djay Pro's LED feedback, the real unit)
    func handleIn(_ msg: MidiMsg, port: String) {
        lock.lock(); defer { lock.unlock() }
        let t = now()
        if let at = sentRecent["\(msg.kind.rawValue)|\(msg.channel)|\(msg.number)|\(msg.value)"], t - at < Emulator.echoWindow {
            return                      // our own send coming back: not a new press
        }
        let id = inMap[msg.channel << 8 | msg.number]
        addLog(["time": Emulator.clockFmt.string(from: Date()),
                "id": id ?? "(unmapped ch\(msg.channel + 1) #\(msg.number))", "type": msg.kind.rawValue,
                "channel": msg.channel + 1, "number": msg.number, "value": msg.value, "port": port])
        guard let id else { return }
        switch msg.kind {
        case .cc: litFor(id, Emulator.inLight * 1000)
        case .noteOn where msg.value > 0: until[id] = max(until[id] ?? 0, t + Emulator.inHold)
        default: until[id] = 0          // note_off or note_on velocity 0: the auto light ends now
        }
    }


    // ---- the web emulator's other routes (core.py down/up/set_value/jog/deck/release_all), M6
    private func noteOf(_ id: Any?) throws -> (Control, Int, Int) {
        let c = try get(id)
        if closed { throw EmuError.unsendable("emulator is closed") }
        guard c.midi.known, let chan = c.midi.channel else {
            throw EmuError.unsendable("control '\(c.id)' has no known MIDI number; nothing sent")
        }
        guard let note = c.midi.note else {
            throw EmuError.bad("control '\(c.id)' has no note: use /set (knob/fader) or /jog")
        }
        return (c, c.midi.note_channel ?? chan, note)
    }

    func down(_ id: Any?) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let (c, ch, note) = try noteOf(id)
        send(c.id, .noteOn, ch, note, 127)
        until[c.id] = now() + 3600
        return ["sent": "note_on", "channel": ch + 1, "number": note, "value": 127]
    }

    func up(_ id: Any?) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let (c, ch, note) = try noteOf(id)
        until[c.id] = 0
        send(c.id, release, ch, note, 0)
        return ["sent": "note_off", "channel": ch + 1, "number": note, "value": 0]
    }

    private func intIn(_ v: Any?, _ r: ClosedRange<Int>, _ what: String) throws -> Int {
        guard let n = v as? NSNumber, !Emulator.isBool(n), n.doubleValue == n.doubleValue.rounded(), r.contains(n.intValue) else {
            throw EmuError.bad(what)
        }
        return n.intValue
    }

    func setValue(_ id: Any?, _ value: Any?, ring: Bool) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        _ = try get(id)
        let v = try intIn(value, 0...127, "\"value\" must be an integer 0-127")
        return try press(id, holdMs: 300, value: v, ring: ring)
    }

    func jog(_ id: Any?, _ delta: Any?, ring: Bool) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let c = try get(id)
        if c.shape != "jog" { throw EmuError.bad("control '\(c.id)' is not a jog wheel") }
        let d = try intIn(delta, -63...63, "\"delta\" must be a non-zero integer from -63 to 63")
        if d == 0 { throw EmuError.bad("\"delta\" must be a non-zero integer from -63 to 63") }
        return try press(id, holdMs: 150, value: ((d % 128) + 128) % 128, ring: ring)
    }

    static let deckButtons = ["play": "play", "cue": "cue", "sync": "sync", "shift": "shift", "hotcue": "hot cue",
                              "loop": "loop", "fx": "fx", "neuralmix": "neural mix"]
    static let deckSets = ["volume": "volume", "tempo": "tempo", "filter": "filter", "high": "high", "mid": "mid", "low": "low"]

    func deck(_ deck: Any?, _ action: Any?, _ value: Any?, holdMs: Any?) throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let d = String(describing: deck ?? "None").uppercased()
        func did(_ part: String) throws -> String {
            guard d == "A" || d == "B" else { throw EmuError.bad("\"deck\" must be \"A\" or \"B\"") }
            return d + " " + part
        }
        let a = String(describing: action ?? "None").lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
        if let part = Emulator.deckButtons[a] { return try press(try did(part), holdMs: holdMs, value: nil, ring: false) }
        if a == "load" { _ = try did("x"); return try press(d == "A" ? "button 1" : "button 2", holdMs: holdMs, value: nil, ring: false) }
        if a.hasPrefix("pad"), let n = Int(a.dropFirst(3)), (1...8).contains(n) { return try press(try did(a), holdMs: holdMs, value: nil, ring: false) }
        if let part = Emulator.deckSets[a] { return try setValue(try did(part), value, ring: false) }
        if a == "jog" { return try jog(try did("jog"), value, ring: false) }
        throw EmuError.bad("unknown deck action '\(action ?? "None")'; valid: " +
            (Array(Emulator.deckButtons.keys) + ["load", "pad1..pad8", "jog"] + Array(Emulator.deckSets.keys)).sorted().joined(separator: ", "))
    }

    func releaseAll() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let keys = Array(held)
        for k in keys { send("(release_all)", .noteOff, k >> 8, k & 0xFF, 0) }
        until.removeAll()
        return ["released": keys.count]
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        for key in held { send("(close)", .noteOff, key >> 8, key & 0xFF, 0) }
        closed = true
    }

    // JSON true/false arrive as NSNumber backed by CFBoolean
    static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    static func bool(_ v: Any?) -> Bool? {
        guard let n = v as? NSNumber, isBool(n) else { return nil }
        return n.boolValue
    }
}
