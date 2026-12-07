// View.swift: the house first row (ON OFF · name · TOP ✕), the red lines of crashed holders, one row per resource
// (free / held by whom, for what, since when, time left, who waits, MARKO), and the history behind one word.
import AppKit
import SwiftUI

enum Ink {
    static let bg = Color(white: 0.09)
    static let text = Color(white: 0.92)
    static let grey = Color(white: 0.55)
    static let faint = Color(white: 0.32)
    static let green = Color(red: 0.30, green: 0.85, blue: 0.45)
    static let amber = Color(red: 0.91, green: 0.64, blue: 0.24)
    static let red = Color(red: 0.95, green: 0.32, blue: 0.30)
    static let row = Color(white: 0.13)
}

extension View {
    func axButton(_ label: String, id: String, value: String? = nil, _ action: @escaping () -> Void) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
            .accessibilityValue(value ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

struct Holder: Identifiable { let id: String; let who: String; let what: String; let app: String; let since: Double; let left: Int }
struct Waiting: Identifiable { let id: String; let who: String; let waited: Int }
struct Row: Identifiable {
    let id: String; let capacity: Int; let rule: String; let state: String
    let holders: [Holder]; let waiting: [Waiting]
}

final class Model: ObservableObject {
    @Published var rows: [Row] = []
    @Published var alarms: [Event] = []
    @Published var history: [Event] = []
    @Published var front = ""
    @Published var serverNote = "starting"
    private var timer: Timer?

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        let s = Engine.shared.snap()
        front = s.status["front_app"] as? String ?? ""
        rows = (s.status["resources"] as? [[String: Any]] ?? []).map { r in
            let hs = (r["holders"] as? [[String: Any]] ?? []).enumerated().map { i, h in
                Holder(id: "\(i)" + (h["token_hint"] as? String ?? ""), who: h["who"] as? String ?? "", what: h["what"] as? String ?? "",
                       app: h["app"] as? String ?? "", since: h["since"] as? Double ?? 0, left: h["left"] as? Int ?? 0)
            }
            let ws = (r["waiting"] as? [[String: Any]] ?? []).enumerated().map { i, w in
                Waiting(id: "\(i)", who: w["who"] as? String ?? "", waited: w["waited"] as? Int ?? 0)
            }
            return Row(id: r["name"] as? String ?? "", capacity: r["capacity"] as? Int ?? 1, rule: r["rule"] as? String ?? "",
                       state: r["state"] as? String ?? "free", holders: hs, waiting: ws)
        }
        alarms = s.alarms
        history = s.history
        AppDelegate.shared?.updateMenuBar(held: rows.filter { !$0.holders.isEmpty }.count,
                                          marko: rows.contains { $0.state == "marko" }, alarm: !alarms.isEmpty)
    }
    static func clock(_ t: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: t))
    }
    static func left(_ s: Int) -> String { s < 60 ? "\(s) s left" : (s < 3600 ? "\(s / 60) min left" : "\(s / 3600) h \(s % 3600 / 60) min left") }
    static func ago(_ s: Int) -> String { s < 60 ? "\(s) s" : (s < 3600 ? "\(s / 60) min" : "\(s / 3600) h") }
}

/// ON OFF · the name · TOP ✕ (MANTRA_MANIFEST swift-apps.md)
struct TopRow: View {
    @AppStorage("onTop") private var onTop = false
    var body: some View {
        ZStack {
            Text("Dispatcher").font(.system(size: 15, weight: .bold)).foregroundStyle(Ink.text)
            HStack(spacing: 10) {
                Text("ON").foregroundStyle(Ink.green)
                Text("OFF").foregroundStyle(Ink.grey)
                    .contentShape(Rectangle()).onTapGesture { NSApp.terminate(nil) }
                    .axButton("Off", id: "off") { DispatchQueue.main.async { NSApp.terminate(nil) } }
                    .help("OFF quits the Dispatcher: every lease is kept on disk, a worker's next `dispatch` starts it again")
                Spacer()
                Text("TOP").foregroundStyle(onTop ? Ink.green : Ink.grey)
                    .contentShape(Rectangle()).onTapGesture { onTop.toggle(); TopRow.float(onTop) }
                    .axButton("Top", id: "top", value: onTop ? "on" : "off") { onTop.toggle(); TopRow.float(onTop) }
                    .help("Always on top: green, the window stays above every other window")
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.grey)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
                    .onTapGesture { AppDelegate.shared?.window.orderOut(nil) }
                    .axButton("Close window", id: "close") { AppDelegate.shared?.window.orderOut(nil) }
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
        }
        .frame(height: 30)
    }
    static func float(_ on: Bool) {
        AppDelegate.shared?.enforceOneTitle()
        for w in NSApp.windows where w.title.hasPrefix(APP_NAME) { w.level = on ? .floating : .normal }
    }
}

struct DispatcherView: View {
    @ObservedObject var model: Model
    @State private var showHistory = false
    let margin: CGFloat = 14

    var body: some View {
        VStack(spacing: 0) {
            TopRow().padding(.horizontal, margin).padding(.leading, 0).padding(.top, 4)
            GeometryReader { g in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.alarms.indices, id: \.self) { i in alarmLine(model.alarms[i]) }
                        if !model.alarms.isEmpty {
                            Text("CLEAR THE RED LINES").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(Ink.grey)
                                .contentShape(Rectangle()).onTapGesture { Engine.shared.dismissAlarms(); model.refresh() }
                                .axButton("Clear the red lines", id: "clear") { Engine.shared.dismissAlarms(); model.refresh() }
                        }
                        ForEach(model.rows) { r in rowView(r) }
                        Text(showHistory ? "HISTORY ▾" : "HISTORY ▸")
                            .font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.grey)
                            .padding(.top, 6)
                            .contentShape(Rectangle()).onTapGesture { showHistory.toggle() }
                            .axButton("History", id: "history", value: showHistory ? "open" : "closed") { showHistory.toggle() }
                        if showHistory {
                            ForEach(model.history.indices, id: \.self) { i in historyLine(model.history[i]) }
                        }
                        Text("front app: \(model.front) · \(model.serverNote) · v\(VERSION)")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.faint)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                    .frame(width: max(100, g.size.width - 2 * margin), alignment: .leading)
                    .clipped()
                    .padding(margin)
                }
            }
        }
        .frame(minWidth: 440, idealWidth: 520, maxWidth: .infinity, minHeight: 300, idealHeight: 600, maxHeight: .infinity)
        .background(Ink.bg)
        .ignoresSafeArea(.container, edges: .top)
    }

    func alarmLine(_ e: Event) -> some View {
        Text("\(e.kind == "expired" ? "EXPIRED WITHOUT RELEASE" : "HOLDER GONE") · \(e.resource) · \(e.who)\(e.what.isEmpty ? "" : " · " + e.what) · \(Model.clock(e.at))")
            .font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.red)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(e.detail)
    }

    func rowView(_ r: Row) -> some View {
        let marko = r.state == "marko"
        let word = marko ? "MARKO" : (r.holders.isEmpty ? "FREE" : (r.holders.count >= r.capacity ? "HELD" : "\(r.holders.count)/\(r.capacity)"))
        let colour = marko ? Ink.red : (r.holders.isEmpty ? Ink.green : Ink.amber)
        let now = Date().timeIntervalSince1970
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(r.id).font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(Ink.text)
                Text(word).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(colour)
                if r.capacity > 1 { Text("×\(r.capacity)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.faint) }
                Spacer()
                Text("MARKO").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(marko ? Ink.red : Ink.faint)
                    .contentShape(Rectangle()).onTapGesture { _ = Engine.shared.setMarko(r.id, !marko); model.refresh() }
                    .axButton("Marko is working on \(r.id)", id: "marko-\(r.id)", value: marko ? "on" : "off") { _ = Engine.shared.setMarko(r.id, !marko); model.refresh() }
                    .help(marko ? "You are working here: workers wait. Click when you are done." : "Click when you work here yourself: workers wait until you click again.")
            }
            ForEach(r.holders) { h in
                Text("\(h.who)\(h.what.isEmpty ? "" : " · " + h.what)\(h.app.isEmpty ? "" : " · into " + h.app) · since \(Model.clock(h.since)) (\(Model.ago(Int(now - h.since)))) · \(Model.left(h.left))")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !r.waiting.isEmpty {
                Text("waiting: " + r.waiting.map { "\($0.who) (\(Model.ago($0.waited)))" }.joined(separator: ", "))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if r.id == "keyboard" {
                Text("front app now: \(model.front)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.faint)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Ink.row))
        .help(r.rule)
    }

    func historyLine(_ e: Event) -> some View {
        Text("\(Model.clock(e.at))  \(e.kind)  \(e.resource)  \(e.who)\(e.what.isEmpty ? "" : " · " + e.what)  \(e.detail)")
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(e.kind == "expired" || e.kind == "holder-gone" ? Ink.red : Ink.grey)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
