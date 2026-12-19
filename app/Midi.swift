// Midi.swift: our own virtual CoreMIDI device, named like the app.
// - a virtual SOURCE: djay Pro sees it as the controller and receives our presses, turns and slides;
// - a virtual DESTINATION: djay Pro sends the lights (LED feedback) to it;
// - an input port on every other source (the real unit when attached), inputs only: we never open anyone's output.
// Our own source is not listened to, so our sends never come back as echoes (the Emulator still keeps the 0.25 s
// echo guard of core.py for anything that loops back through another app).
import CoreMIDI
import Foundation

struct MidiMsg {
    enum Kind: String { case noteOn = "note_on", noteOff = "note_off", cc = "control_change" }
    let kind: Kind
    let channel: Int      // 0-15
    let number: Int       // note or controller
    let value: Int        // velocity or value
}

final class Midi {
    let name: String
    var onReceive: ((MidiMsg, String) -> Void)?

    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private var dest = MIDIEndpointRef()
    private var inPort = MIDIPortRef()
    private var connected: [MIDIEndpointRef] = []
    private var names: [String] = []          // refCon index - 1 -> port name
    private let lock = NSLock()
    private(set) var ok = false

    init(name: String) { self.name = name }

    /// The names we listen on, for /state "listen".
    var listening: [String] {
        lock.lock(); defer { lock.unlock() }
        return ["(device) " + name] + names.dropFirst()
    }

    func start() {
        var st = MIDIClientCreateWithBlock(name as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connectSources() } }
        }
        guard st == noErr else { NSLog("[Midi] client failed: \(st)"); return }
        st = MIDISourceCreate(client, name as CFString, &source)
        guard st == noErr else { NSLog("[Midi] source failed: \(st)"); return }
        names = [name]                                       // index 1: our destination
        st = MIDIDestinationCreateWithBlock(client, name as CFString, &dest) { [weak self] list, _ in
            self?.parse(list, port: self?.name ?? "")
        }
        if st != noErr { NSLog("[Midi] destination failed: \(st)") }
        st = MIDIInputPortCreateWithBlock(client, "in" as CFString, &inPort) { [weak self] list, refCon in
            guard let self else { return }
            let i = Int(bitPattern: refCon) - 1
            self.lock.lock()
            let port = (i >= 0 && i < self.names.count) ? self.names[i] : "?"
            self.lock.unlock()
            self.parse(list, port: port)
        }
        if st != noErr { NSLog("[Midi] input port failed: \(st)") }
        ok = true
        connectSources()
    }

    /// Listen on every source except our own (new devices are picked up when the MIDI setup changes).
    func connectSources() {
        guard inPort != 0 else { return }
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            if src == source || connected.contains(src) { continue }
            let label = Midi.displayName(src)
            if label == name { continue }                    // another copy of ourselves: never listen to it
            lock.lock()
            names.append(label)
            let idx = names.count
            lock.unlock()
            if MIDIPortConnectSource(inPort, src, UnsafeMutableRawPointer(bitPattern: idx)) == noErr {
                connected.append(src)
            }
        }
    }

    static func displayName(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s) == noErr, let v = s?.takeRetainedValue() {
            return v as String
        }
        return "?"
    }

    /// Send one 3-byte channel message out of our virtual source.
    func send(_ m: MidiMsg) {
        guard source != 0 else { return }
        let status: UInt8
        switch m.kind {
        case .noteOn: status = 0x90
        case .noteOff: status = 0x80
        case .cc: status = 0xB0
        }
        let bytes: [UInt8] = [status | UInt8(m.channel & 0x0F), UInt8(m.number & 0x7F), UInt8(m.value & 0x7F)]
        var list = MIDIPacketList()
        let pkt = MIDIPacketListInit(&list)
        _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, pkt, 0, bytes.count, bytes)
        MIDIReceived(source, &list)
    }

    func stop() {
        if source != 0 { MIDIEndpointDispose(source); source = 0 }
        if dest != 0 { MIDIEndpointDispose(dest); dest = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
    }

    // Channel voice messages only (note on/off, CC), with running status; everything else is skipped.
    private func parse(_ list: UnsafePointer<MIDIPacketList>, port: String) {
        for pkt in list.unsafeSequence() {
            let len = Int(pkt.pointee.length)
            let bytes: [UInt8] = withUnsafeBytes(of: pkt.pointee.data) { Array($0.prefix(len)) }
            var i = 0
            var running: UInt8 = 0
            while i < bytes.count {
                var st = bytes[i]
                if st >= 0xF8 { i += 1; continue }               // realtime byte
                if st & 0x80 != 0 {
                    i += 1
                    if st >= 0xF0 { running = 0; while i < bytes.count && bytes[i] & 0x80 == 0 { i += 1 }; continue }
                    running = st
                } else {
                    st = running
                    if st == 0 { i += 1; continue }
                }
                let hi = st & 0xF0
                let need = (hi == 0xC0 || hi == 0xD0) ? 1 : 2
                guard i + need <= bytes.count else { break }
                defer { i += need }
                let ch = Int(st & 0x0F)
                let a = Int(bytes[i]), b = need == 2 ? Int(bytes[i + 1]) : 0
                let msg: MidiMsg
                switch hi {
                case 0x90: msg = MidiMsg(kind: .noteOn, channel: ch, number: a, value: b)
                case 0x80: msg = MidiMsg(kind: .noteOff, channel: ch, number: a, value: b)
                case 0xB0: msg = MidiMsg(kind: .cc, channel: ch, number: a, value: b)
                default: continue
                }
                onReceive?(msg, port)
            }
        }
    }
}
