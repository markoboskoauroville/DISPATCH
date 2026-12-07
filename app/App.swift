// Dispatcher (Mantra): the one owner of every shared thing on this Mac (a website account, the keyboard, the front Chrome
// window, a Save panel, Macro Recorder, a long render). Marko, 7.12.2026: "you make distributor now, the dispatcher of
// work, so this collision doesn't happen, build this software right now. So every time I'm working, zero collision and
// zero problems." Workers ask with `dispatch acquire <resource>`; one holder at a time (or N), the others wait in order;
// leases expire, a dead holder frees its lease at once, Marko first. Nothing starts at login: the Star opens it, and
// `dispatch` opens it (quietly, no window) when a worker needs a lease and it is not running.
import AppKit
import SwiftUI

let VERSION = 4
let APP_NAME = "Dispatcher (Mantra)"

@main
struct Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static var shared: AppDelegate?
    var window: NSWindow!
    let model = Model()
    let server = Server()
    var item: NSStatusItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        AppDelegate.shared = self
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // --shot <png>: draws both tabs off screen from the real state, writes nothing, shows nothing, quits
        if let i = CommandLine.arguments.firstIndex(of: "--shot"), i + 1 < CommandLine.arguments.count {
            Engine.shared.start(quiet: true); Ledger.shared.start(readOnly: true)
            Shot.write(CommandLine.arguments[i + 1], model: model); exit(0)
        }
        Engine.shared.start()
        Ledger.shared.start()
        server.onState = { [weak self] s in DispatchQueue.main.async { self?.model.serverNote = s } }
        server.start()
        watchFront()
        makeWindow()
        makeMenuBarItem()
        model.start()
        // `dispatch` starts it with --quiet when a worker needs a lease: no window then, only the menu-bar item
        let quiet = CommandLine.arguments.contains("--quiet")
        if quiet { NSApp.setActivationPolicy(.accessory) } else { window.orderFrontRegardless() }
        if UserDefaults.standard.bool(forKey: "onTop") { window.level = .floating }
        enforceOneTitle()
        DispatchQueue.main.async { self.enforceOneTitle() }
        Updater.checkAtStart()
    }

    func makeWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
                         styleMask: [.titled, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = APP_NAME
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 440, height: 300)
        w.standardWindowButton(.closeButton)?.isHidden = true
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true
        let host = NSHostingView(rootView: DispatcherView(model: model))
        host.sizingOptions = []
        w.contentView = host
        w.delegate = self
        if !w.setFrameUsingName("DispatcherMain") {
            let v = (NSScreen.screens.last ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            w.setFrame(NSRect(x: v.maxX - 520 - 12, y: v.minY + 12, width: 520, height: 600), display: false)
        }
        w.setFrameAutosaveName("DispatcherMain")
        window = w
    }

    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        window.orderFrontRegardless()
        enforceOneTitle()
    }

    /// the front app, read by notification on the main thread and handed to the engine (the keyboard lease reports it)
    func watchFront() {
        func put(_ a: NSRunningApplication?) { Engine.shared.setFront(a?.localizedName ?? "", a?.bundleIdentifier ?? "") }
        put(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            put(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }

    // MARK: menu bar: "DSP" and the number of resources held now; its menu lists them

    func makeMenuBarItem() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        it.button?.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        it.button?.title = "DSP"
        let menu = NSMenu()
        menu.delegate = self
        it.menu = menu
        item = it
    }
    func updateMenuBar(held: Int, marko: Bool, alarm: Bool) {
        item?.button?.title = "DSP" + (held > 0 ? " \(held)" : "") + (marko ? " M" : "") + (alarm ? " !" : "")
        item?.button?.contentTintColor = alarm ? .systemRed : (marko ? .systemOrange : nil)
    }

    @objc func openWindow() { showWindow() }
    @objc func markoKeyboard() { _ = Engine.shared.setMarko("keyboard", !Engine.shared.markoOn("keyboard")); model.refresh() }
    @objc func turnOff() { DispatchQueue.main.async { NSApp.terminate(nil) } }

    /// one title only (MANTRA_MANIFEST modules/one-title-only.md): the system title is never drawn
    func enforceOneTitle() {
        guard let w = window else { return }
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        if let bar = w.standardWindowButton(.closeButton)?.superview {
            for v in bar.subviews { if let t = v as? NSTextField, t.stringValue == w.title { t.isHidden = true } }
        }
    }
    func windowDidBecomeKey(_ n: Notification) { enforceOneTitle() }
    func windowDidResignKey(_ n: Notification) { enforceOneTitle() }
    func windowDidResize(_ n: Notification) { enforceOneTitle() }
    func windowDidEnterFullScreen(_ n: Notification) { enforceOneTitle() }
    func windowDidExitFullScreen(_ n: Notification) { enforceOneTitle() }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: "Open Dispatcher", action: #selector(openWindow), keyEquivalent: ""))
        menu.addItem(.separator())
        let st = Engine.shared.status()
        for r in (st["resources"] as? [[String: Any]] ?? []) {
            let name = r["name"] as? String ?? ""
            let hs = r["holders"] as? [[String: Any]] ?? []
            let ws = r["waiting"] as? [[String: Any]] ?? []
            var line = name + ": "
            if (r["state"] as? String) == "marko" { line += "MARKO IS WORKING" }
            else if hs.isEmpty { line += "free" }
            else { line += hs.map { "\($0["who"] as? String ?? "")" }.joined(separator: ", ") }
            if !ws.isEmpty { line += " · \(ws.count) waiting" }
            let mi = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            mi.isEnabled = false
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let k = NSMenuItem(title: "Marko is working: keyboard", action: #selector(markoKeyboard), keyEquivalent: "")
        k.state = Engine.shared.markoOn("keyboard") ? .on : .off
        menu.addItem(k)
        menu.addItem(NSMenuItem(title: "OFF (quit Dispatcher)", action: #selector(turnOff), keyEquivalent: ""))
        for i in menu.items where i.action != nil { i.target = self }
    }
}
