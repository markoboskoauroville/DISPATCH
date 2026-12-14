// Dispatcher (Mantra): the one owner of every shared thing on this Mac (a website account, the keyboard, the front Chrome
// window, a Save panel, Macro Recorder, a long render). Marko, 7.12.2026: "you make distributor now, the dispatcher of
// work, so this collision doesn't happen, build this software right now. So every time I'm working, zero collision and
// zero problems." Workers ask with `dispatch acquire <resource>`; one holder at a time (or N), the others wait in order;
// leases expire, a dead holder frees its lease at once, Marko first. Nothing starts at login: the Star opens it, and
// `dispatch` opens it (quietly, no window) when a worker needs a lease and it is not running.
import AppKit
import SwiftUI

let VERSION = 5
let APP_NAME = "Dispatcher (Mantra)"

@main
struct Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // v5: no Dock icon, no menu-bar item, ever
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static var shared: AppDelegate?
    var window: NSWindow!
    let model = Model()
    let server = Server()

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
        model.start()
        // `dispatch` starts it with --quiet when a worker needs a lease: no window then. v5: never a menu-bar item
        // or Dock icon; the window opens with `open -a "Dispatcher (Mantra)"` or `dispatch show`
        let quiet = CommandLine.arguments.contains("--quiet")
        if !quiet { showWindow() }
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
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
