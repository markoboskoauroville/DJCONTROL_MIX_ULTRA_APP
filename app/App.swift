// DJControl Mix Ultra (app): the Mac app twin of the web emulator (MIX_ULTRA_EMULATOR, 127.0.0.1:8851).
// Marko, 19.12.2026: "the control and mix ultra emulator should become an actual Swift app ... called long name DJ
// control mix ultra ... in parentheses, add app ... two devices. One is an app device ... and one is web".
// One face, two shells: the SAME panel.html + face.svg (bundled in web/) shown in a WKWebView; its API calls are
// answered in Swift (WebHost -> Router -> Emulator); MIDI goes out on our own virtual CoreMIDI device of this name.
import AppKit

let VERSION = 3
let APP_NAME = "DJControl Mix Ultra (app)"

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    var window: NSWindow!
    var host: WebHost!
    var emu: Emulator!
    var midi: Midi!
    var api: LocalAPI!

    func applicationDidFinishLaunching(_ note: Notification) {
        let table = Table.load()
        midi = Midi(name: APP_NAME)
        emu = Emulator(table: table, midi: midi)
        let e = emu!
        midi.onReceive = { msg, port in e.handleIn(msg, port: port) }
        midi.start()
        e.listen = midi.listening
        let router = Router(emu: e)
        host = WebHost(router: router)
        api = LocalAPI(router: router)     // M5b: the same routes on 127.0.0.1:8852
        api.start()

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = APP_NAME
        window.contentView = host.webView
        window.center()
        window.setFrameAutosaveName("main")
        window.makeKeyAndOrderFront(nil)
        buildMenu()
        NSApp.activate(ignoringOtherApps: true)
        Updater.checkAtStart()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        api?.stop()
        emu?.close()          // never leave a note hanging
        midi?.stop()
    }

    @objc func checkUpdates(_ sender: Any?) { Updater.checkAtStart(delay: 0, manual: true) }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About \(APP_NAME) v\(VERSION)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let up = NSMenuItem(title: "Check for Updates…", action: #selector(checkUpdates(_:)), keyEquivalent: "")
        up.target = self
        appMenu.addItem(up)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(APP_NAME)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let winItem = NSMenuItem()
        main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        NSApp.mainMenu = main
        NSApp.windowsMenu = winMenu
    }
}
