// Engine.swift: the leases. Every shared thing on the Mac is a named RESOURCE that only `capacity` holders may have at a
// time; the others wait in a fair first-come-first-served queue. Marko, 7.12.2026: "you make distributor now, the
// dispatcher of work, so this collision doesn't happen ... So every time I'm working, zero collision and zero problems."
//
// Safety rails: a lease EXPIRES (ttl, renewed by its holder); a lease whose holder process is gone (pid + its start time,
// so a reused pid never counts) is freed at the next tick (1 s); a waiter that stops asking for 15 s, or whose process is
// gone, leaves the queue. MARKO FIRST: while Marko works on a resource nobody new is granted it. Everything is written to
// ~/.mantra/dispatcher/ so a restart remembers who holds what.
import AppKit
import Foundation

struct Resource: Codable { var name: String; var capacity: Int; var rule: String; var builtin: Bool }
struct Lease: Codable {
    var token: String, resource: String, who: String, what: String
    var pid: Int32, pidStart: Double, app: String
    var since: Double, expires: Double, ttl: Double, waited: Double
    var project: String?             // v2: the project the work is for (the Spending tab)
    var place: String?               // v4: where Marko was when it was granted (JSON from the client); given back on release
}
struct Waiter: Codable {
    var ticket: String, resource: String, who: String, what: String
    var pid: Int32, pidStart: Double, app: String, ttl: Double
    var since: Double, lastPoll: Double
}
struct Event: Codable { var at: Double; var kind: String; var resource: String; var who: String; var what: String; var detail: String }
private struct Saved: Codable { var leases: [Lease]; var marko: [String: Double]; var alarms: [Event] }
private struct Custom: Codable { var resources: [Resource] }

final class Engine {
    static let shared = Engine()
    static let DEFAULTS: [Resource] = [
        Resource(name: "higgsfield-web", capacity: 1, rule: "the whole Higgsfield step: set prompt, references, model, resolution, Unlimited ON, read back, Generate, and the download of its result (one prompt box is shared by every tab)", builtin: true),
        Resource(name: "suno-web", capacity: 1, rule: "the whole Suno step: set the song, Create, and the download of its result (one Suno account in one Chrome)", builtin: true),
        Resource(name: "chrome-front", capacity: 1, rule: "bringing any Chrome window or tab to the front, and working in it while it must stay in front", builtin: true),
        Resource(name: "keyboard", capacity: 1, rule: "any real keystroke or click; the holder names the target app (--app) and reads the front app right before each key (dispatch guard-key)", builtin: true),
        Resource(name: "save-panel", capacity: 1, rule: "from the click that opens a Save or Open panel until that panel is answered; nobody else presses a panel meanwhile", builtin: true),
        Resource(name: "macro-recorder", capacity: 1, rule: "a run of Macro Recorder (Mantra) as a hand; dispatch starts Macro Recorder if it is not running", builtin: true),
        Resource(name: "gpu-render", capacity: 1, rule: "a long render: Google Earth frames, Blender, long ffmpeg; one at a time", builtin: true),
        Resource(name: "speechify-batch", capacity: 1, rule: "a batch of Speechify voice renders (one account, one queue)", builtin: true),
        Resource(name: "google-earth", capacity: 1, rule: "Google Earth Pro: its window, its tour or movie export", builtin: true),
        Resource(name: "chrome-extension-browser", capacity: 1, rule: "the Claude Chrome extension's selected browser/profile is ONE per session (select_browser moves every worker): hold it the whole time you work in one Chrome profile; say the profile in --what", builtin: true),
    ]
    static let MAX_TTL: Double = 4 * 3600
    static let WAITER_STALE: Double = 15

    let dir = NSHomeDirectory() + "/.mantra/dispatcher"
    private let lock = NSLock()
    private(set) var resources: [Resource] = []
    private var leases: [Lease] = []
    private var waiters: [Waiter] = []
    private var marko: [String: Double] = [:]
    private var alarms: [Event] = []
    private var history: [Event] = []
    private var front = ""            // the front app, kept by NSWorkspace notifications on the main thread
    private var frontBundle = ""
    private var timer: DispatchSourceTimer?

    // MARK: start

    func start(quiet: Bool = false) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        lock.lock()
        var list = Engine.DEFAULTS
        if let d = FileManager.default.contents(atPath: dir + "/resources.json"), let c = try? JSONDecoder().decode(Custom.self, from: d) {
            for r in c.resources where !list.contains(where: { $0.name == r.name }) { list.append(r) }
            for r in c.resources where !Engine.DEFAULTS.contains(where: { $0.name == r.name }) {
                if let i = list.firstIndex(where: { $0.name == r.name }) { list[i] = r }
            }
        }
        resources = list
        if let d = FileManager.default.contents(atPath: dir + "/state.json"), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            leases = s.leases; marko = s.marko; alarms = s.alarms
        }
        if let txt = try? String(contentsOfFile: dir + "/history.jsonl", encoding: .utf8) {
            for line in txt.split(separator: "\n").suffix(500) {
                if let e = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)) { history.append(e) }
            }
        }
        lock.unlock()
        if quiet { return }                  // --shot: read only, no event, no tick
        note("app-start", "", "Dispatcher", "v\(VERSION)", "\(leases.count) lease(s) remembered")
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func setFront(_ name: String, _ bundle: String) { lock.lock(); front = name; frontBundle = bundle; lock.unlock() }

    // MARK: processes

    static func procStart(_ pid: Int32) -> Double {
        guard pid > 0 else { return 0 }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        let tv = info.kp_proc.p_un.__p_starttime
        return Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
    }
    static func alive(_ pid: Int32, _ start: Double) -> Bool {
        guard pid > 0 else { return true }                   // no process named: only the ttl ends it
        if kill(pid, 0) != 0 && errno != EPERM { return false }
        if start > 0 { let s = procStart(pid); if s == 0 || abs(s - start) > 1 { return false } }
        return true
    }

    // MARK: the API's verbs (each called from the server's threads)

    func acquire(_ a: [String: Any]) -> (Int, [String: Any]) {
        let name = (a["resource"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let who = (a["who"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let what = a["what"] as? String ?? ""
        let app = a["app"] as? String ?? ""
        let ttl = min(Engine.MAX_TTL, max(5, num(a["ttl"]) ?? 600))
        let pid = Int32(num(a["pid"]) ?? 0)
        let ticket = a["ticket"] as? String ?? ""
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        guard let res = resources.first(where: { $0.name == name }) else {
            return (404, ["error": "unknown resource \(name.isEmpty ? "(none given)" : name): see `dispatch resources`, or `dispatch define`"])
        }
        guard !who.isEmpty else { return (400, ["error": "--who is required: the worker's name, so others see who holds it"]) }
        if name == "keyboard" && app.isEmpty { return (400, ["error": "keyboard needs --app \"<the app the keys go to>\""]) }
        // the same worker asking again for what it already holds: the same lease, renewed (nested use, e.g. macdialog inside a step)
        if let i = leases.firstIndex(where: { $0.resource == name && $0.who == who }) {
            leases[i].expires = max(leases[i].expires, now + ttl)
            if let w = waiters.firstIndex(where: { $0.ticket == ticket }) { waiters.remove(at: w) }
            save()
            return (200, grantReply(leases[i], reentrant: true))
        }
        var w: Waiter
        var isNew = false
        if let i = waiters.firstIndex(where: { $0.ticket == ticket && !ticket.isEmpty }) {
            waiters[i].lastPoll = now
            w = waiters[i]
        } else {
            let start = Engine.procStart(pid)
            w = Waiter(ticket: ticket.isEmpty ? Engine.newId("q") : ticket, resource: name, who: who, what: what, pid: pid,
                       pidStart: start, app: app, ttl: ttl, since: num(a["since"]) ?? now, lastPoll: now)
            waiters.append(w)
            isNew = true
        }
        let queue = waiters.filter { $0.resource == name }
        let pos = queue.firstIndex(where: { $0.ticket == w.ticket }) ?? 0
        let holders = leases.filter { $0.resource == name }
        let free = res.capacity - holders.count
        if marko[name] == nil && pos < free {
            waiters.removeAll { $0.ticket == w.ticket }
            let l = Lease(token: Engine.newId("t"), resource: name, who: who, what: what, pid: w.pid, pidStart: w.pidStart,
                          app: app, since: now, expires: now + w.ttl, ttl: w.ttl, waited: now - w.since,
                          project: (a["project"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            leases.append(l)
            record("granted", l.resource, l.who, l.what, l.waited >= 1 ? "after waiting \(Engine.dur(l.waited))" : "at once")
            save()
            return (200, grantReply(l, reentrant: false))
        }
        if isNew { record("queued", name, who, what, marko[name] != nil ? "Marko is working here" : "behind \(holders.map { $0.who }.joined(separator: ", "))") }
        var r: [String: Any] = ["state": "queued", "ticket": w.ticket, "position": pos + 1, "resource": name,
                                "holders": holders.map { ["who": $0.who, "what": $0.what, "left": Int(max(0, $0.expires - now))] },
                                "ahead": Array(queue.prefix(pos).map { $0.who }), "waited": Int(now - w.since)]
        if marko[name] != nil { r["marko"] = true }
        return (202, r)
    }

    private func grantReply(_ l: Lease, reentrant: Bool) -> [String: Any] {
        var r: [String: Any] = ["state": "granted", "token": l.token, "resource": l.resource, "who": l.who,
                                "expires": l.expires, "ttl": l.ttl, "waited": Int(l.waited), "reentrant": reentrant]
        if l.resource == "keyboard" || !l.app.isEmpty { r["front_app"] = front; r["front_bundle"] = frontBundle; r["app"] = l.app }
        return r
    }

    func renew(_ a: [String: Any]) -> (Int, [String: Any]) {
        let token = a["token"] as? String ?? ""
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        guard let i = leases.firstIndex(where: { $0.token == token }) else {
            return (404, ["error": "no such lease (released, expired or its holder is gone): acquire again"])
        }
        if let t = num(a["ttl"]) { leases[i].ttl = min(Engine.MAX_TTL, max(5, t)) }
        leases[i].expires = now + leases[i].ttl
        save()
        let l = leases[i]
        var r: [String: Any] = ["state": "renewed", "token": l.token, "resource": l.resource, "expires": l.expires,
                                "waiting": waiters.filter { $0.resource == l.resource }.count]
        if marko[l.resource] != nil { r["marko"] = true }
        if l.resource == "keyboard" { r["front_app"] = front }
        return (200, r)
    }

    func release(_ a: [String: Any]) -> (Int, [String: Any]) {
        let token = a["token"] as? String ?? ""
        let ticket = a["ticket"] as? String ?? ""
        let why = a["why"] as? String ?? ""
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        if !ticket.isEmpty, let i = waiters.firstIndex(where: { $0.ticket == ticket }) {
            let w = waiters.remove(at: i)
            record("gave-up", w.resource, w.who, w.what, why.isEmpty ? "stopped waiting after \(Engine.dur(now - w.since))" : why)
            return (200, ["state": "left-queue", "resource": w.resource])
        }
        guard let i = leases.firstIndex(where: { $0.token == token }) else {
            return (404, ["error": "no such lease (already released, expired or its holder is gone)"])
        }
        let l = leases.remove(at: i)
        record("released", l.resource, l.who, l.what, "held \(Engine.dur(now - l.since))" + (why.isEmpty ? "" : ", " + why))
        save()
        var r: [String: Any] = ["state": "released", "resource": l.resource, "held": Int(now - l.since), "app": l.app, "front_app": front]
        if let p = l.place { r["place"] = p }
        return (200, r)
    }

    /// v4: the client writes down where Marko was at the grant (app, window, Chrome tab); release gives it back
    func setPlace(_ a: [String: Any]) -> (Int, [String: Any]) {
        let token = a["token"] as? String ?? ""
        lock.lock(); defer { lock.unlock() }
        guard let i = leases.firstIndex(where: { $0.token == token }) else { return (404, ["error": "no such lease"]) }
        if let p = a["place"] as? String { leases[i].place = p }
        else if let d = a["place"], let j = try? JSONSerialization.data(withJSONObject: d) { leases[i].place = String(decoding: j, as: UTF8.self) }
        save()
        return (200, ["state": "place-kept"])
    }

    func define(_ a: [String: Any]) -> (Int, [String: Any]) {
        let name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let cap = Int(num(a["capacity"]) ?? 1)
        let rule = a["rule"] as? String ?? ""
        guard name.range(of: "^[a-z0-9][a-z0-9._-]{1,40}$", options: .regularExpression) != nil else {
            return (400, ["error": "a resource name is lower case letters, digits, . _ - (2 to 41 characters)"])
        }
        guard cap >= 1 && cap <= 64 else { return (400, ["error": "capacity is 1 to 64"]) }
        lock.lock(); defer { lock.unlock() }
        if let i = resources.firstIndex(where: { $0.name == name }) {
            if resources[i].builtin { return (409, ["error": "\(name) is built in; its rule stays as shipped"]) }
            resources[i].capacity = cap; if !rule.isEmpty { resources[i].rule = rule }
        } else {
            resources.append(Resource(name: name, capacity: cap, rule: rule.isEmpty ? "(no rule given)" : rule, builtin: false))
        }
        let custom = Custom(resources: resources.filter { !$0.builtin })
        if let d = try? JSONEncoder().encode(custom) { try? d.write(to: URL(fileURLWithPath: dir + "/resources.json"), options: .atomic) }
        record("defined", name, a["who"] as? String ?? "", rule, "capacity \(cap)")
        return (200, ["state": "defined", "name": name, "capacity": cap])
    }

    func setMarko(_ name: String, _ on: Bool, by: String = "Marko") -> (Int, [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        let names = name == "all" ? resources.map { $0.name } : [name]
        guard name == "all" || resources.contains(where: { $0.name == name }) else { return (404, ["error": "unknown resource \(name)"]) }
        for n in names {
            if on { if marko[n] == nil { marko[n] = Date().timeIntervalSince1970 } } else { marko[n] = nil }
        }
        record(on ? "marko-on" : "marko-off", name, by, "", on ? "workers wait while Marko works here" : "workers may go on")
        save()
        return (200, ["state": on ? "marko-on" : "marko-off", "resource": name])
    }
    func markoOn(_ name: String) -> Bool { lock.lock(); defer { lock.unlock() }; return marko[name] != nil }

    func dismissAlarms() { lock.lock(); alarms.removeAll(); save(); lock.unlock() }

    // MARK: reading

    func lease(_ token: String) -> Lease? { lock.lock(); defer { lock.unlock() }; return leases.first { $0.token == token } }

    func frontApp() -> [String: Any] { lock.lock(); defer { lock.unlock() }; return ["app": front, "bundle": frontBundle] }

    func status() -> [String: Any] {
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        let rs: [[String: Any]] = resources.map { r in
            let hs = leases.filter { $0.resource == r.name }
            let ws = waiters.filter { $0.resource == r.name }
            var d: [String: Any] = ["name": r.name, "capacity": r.capacity, "rule": r.rule, "builtin": r.builtin,
                                    "state": marko[r.name] != nil ? "marko" : (hs.count >= r.capacity ? "held" : (hs.isEmpty ? "free" : "shared")),
                                    "holders": hs.map { l in ["token_hint": String(l.token.prefix(6)), "who": l.who, "what": l.what,
                                                              "pid": Int(l.pid), "app": l.app, "since": l.since, "project": l.project ?? "",
                                                              "left": Int(max(0, l.expires - now))] as [String: Any] },
                                    "waiting": ws.map { ["who": $0.who, "what": $0.what, "waited": Int(now - $0.since)] as [String: Any] }]
            if let m = marko[r.name] { d["marko_since"] = m }
            return d
        }
        return ["version": VERSION, "now": now, "front_app": front, "resources": rs,
                "alarms": alarms.map { evDict($0) }]
    }
    func historyList(_ n: Int) -> [[String: Any]] { lock.lock(); defer { lock.unlock() }; return history.suffix(n).map { evDict($0) } }
    private func evDict(_ e: Event) -> [String: Any] {
        ["at": e.at, "kind": e.kind, "resource": e.resource, "who": e.who, "what": e.what, "detail": e.detail]
    }

    struct Snap { var status: [String: Any]; var history: [Event]; var alarms: [Event] }
    func snap() -> Snap {
        let s = status()
        lock.lock(); defer { lock.unlock() }
        return Snap(status: s, history: Array(history.suffix(80).reversed()), alarms: alarms)
    }

    // MARK: the tick: expiry, dead holders, dead waiters

    private func tick() {
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        var changed = false
        var keep: [Lease] = []
        for l in leases {
            if l.expires < now {
                let e = record("expired", l.resource, l.who, l.what, "lease ran out after \(Engine.dur(now - l.since)) without release (crashed or forgot)")
                alarms.append(e); changed = true
            } else if !Engine.alive(l.pid, l.pidStart) {
                let e = record("holder-gone", l.resource, l.who, l.what, "its process \(l.pid) ended without release; freed at once")
                alarms.append(e); changed = true
            } else { keep.append(l) }
        }
        leases = keep
        var stay: [Waiter] = []
        for w in waiters {
            let stale = now - w.lastPoll > Engine.WAITER_STALE
            let gone = !Engine.alive(w.pid, w.pidStart)
            if stale || gone {
                record("gave-up", w.resource, w.who, w.what, gone ? "its process ended while waiting" : "stopped asking (\(Int(now - w.lastPoll)) s)")
                changed = true
            } else { stay.append(w) }
        }
        waiters = stay
        if alarms.count > 50 { alarms.removeFirst(alarms.count - 50) }
        if changed { save() }
    }

    // MARK: files (always called with the lock held)

    private func save() {
        let s = Saved(leases: leases, marko: marko, alarms: alarms)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: URL(fileURLWithPath: dir + "/state.json"), options: .atomic) }
    }
    @discardableResult
    private func record(_ kind: String, _ res: String, _ who: String, _ what: String, _ detail: String) -> Event {
        let e = Event(at: Date().timeIntervalSince1970, kind: kind, resource: res, who: who, what: what, detail: detail)
        history.append(e)
        if history.count > 500 { history.removeFirst(history.count - 500) }
        if let d = try? JSONEncoder().encode(e) {
            let path = dir + "/history.jsonl"
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(d); h.write(Data("\n".utf8)); h.closeFile() }
            else { var x = d; x.append(Data("\n".utf8)); try? x.write(to: URL(fileURLWithPath: path)) }
        }
        return e
    }
    private func note(_ kind: String, _ res: String, _ who: String, _ what: String, _ detail: String) {
        lock.lock(); record(kind, res, who, what, detail); lock.unlock()
    }

    // MARK: small helpers

    static func newId(_ p: String) -> String { p + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20).lowercased() }
    static func dur(_ s: Double) -> String {
        let n = Int(s.rounded())
        if n < 60 { return "\(n) s" }
        if n < 3600 { return "\(n / 60) min \(n % 60) s" }
        return "\(n / 3600) h \(n % 3600 / 60) min"
    }
    private func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }
}
