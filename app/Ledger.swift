// Ledger.swift: what every generation on a paid or metered service cost, for which project, by which worker (v2).
// Marko, 7.12.2026: "I do want to see how many videos are generated, how many images are generated, how much money is
// spent, how much money is spent on the project ... I need to have a complete statistic of how I am spending and what I
// can spend on in this AI aggregator."
//
// Two sources, kept apart and then reconciled:
// - the LEDGER (ledger.jsonl, append-only): a worker holding a lease says what it made (`dispatch log <token> --service
//   higgsfield --kind image --model ... --count N --credits X --free yes|no`); project, worker and resource come from the lease;
// - the TRUTH (transactions.json): the service's own transaction list (`dispatch import higgsfield <file.json>`, the
//   Higgsfield connector's `transactions` items: display_name, credits, action, created_at), each counted once.
// A spend the service charged that no ledger row claims is UNASSIGNED: spend nobody owned up to.
// Prices, plan, euros per credit, billing day and the free routes live in spending.json (editable; seeded with the facts
// of MANTRA_MANIFEST apis/higgsfield-plans-2026-12-06.md, 7.12.2026).
import Foundation

struct LedgerRow: Codable {
    var id: String, at: Double, service: String, kind: String, model: String
    var count: Int, credits: Double, free: Bool, seconds: Double?, note: String
    var project: String, who: String, resource: String
}
struct Txn: Codable { var key: String, service: String, name: String, credits: Double, action: String, at: Double }
struct Price: Codable { var service: String, model: String, kind: String, unit: String, credits: Double; var freeRoute: Bool; var freeUntil: String?; var note: String
                        var freeFrom: String? = nil }
struct ServiceCfg: Codable { var plan: String; var eurPerCredit: Double; var billingDay: Int; var balance: Double?; var balanceAt: Double? }
struct SpendCfg: Codable { var services: [String: ServiceCfg]; var prices: [Price] }

final class Ledger {
    static let shared = Ledger()
    private let lock = NSLock()
    private var rows: [LedgerRow] = []
    private var txns: [Txn] = []
    private(set) var cfg = Ledger.seed
    private var dir: String { Engine.shared.dir }

    static let seed = SpendCfg(
        services: ["higgsfield": ServiceCfg(plan: "ULTRA monthly (99 EUR first month, then 129 EUR; 3,000 credits)", eurPerCredit: 0.033, billingDay: 7, balance: 2895, balanceAt: 1796608800),
                   "suno": ServiceCfg(plan: "(set the plan)", eurPerCredit: 0, billingDay: 1, balance: nil, balanceAt: nil)],
        prices: [
            Price(service: "higgsfield", model: "Nano Banana Pro", kind: "image", unit: "picture", credits: 2, freeRoute: true, freeUntil: "2026-12-14", note: "web only, Unlimited switch ON, up to 2K, 2 at a time; 4K costs 4; connector always charges", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Nano Banana 2", kind: "image", unit: "picture", credits: 2, freeRoute: true, freeUntil: "2026-12-14", note: "web only, 7-day unlimited", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Seedream 5.0 Pro", kind: "image", unit: "picture", credits: 2, freeRoute: true, freeUntil: "2026-12-14", note: "web only, 7-day unlimited", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "GPT Image 2.6", kind: "image", unit: "picture", credits: 2, freeRoute: true, freeUntil: "2026-12-14", note: "low/medium only, 7-day unlimited", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Nano Banana", kind: "image", unit: "picture", credits: 1, freeRoute: true, freeUntil: "2027-12-07", note: "365 days unlimited on web while subscribed (not yet verified on the account)", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Seedream 4.5", kind: "image", unit: "picture", credits: 1, freeRoute: true, freeUntil: "2027-12-07", note: "365 days unlimited on web, up to 4K", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Flux.2 Pro", kind: "image", unit: "picture", credits: 1, freeRoute: true, freeUntil: "2027-12-07", note: "365 days unlimited on web, up to 2K", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Kling O1 Image", kind: "image", unit: "picture", credits: 1, freeRoute: true, freeUntil: "2027-12-07", note: "365 days unlimited on web", freeFrom: "2026-12-07"),
            Price(service: "higgsfield", model: "Soul V2", kind: "image", unit: "picture", credits: 0, freeRoute: true, freeUntil: nil, note: "5,000 free gens a month"),
            Price(service: "higgsfield", model: "MiniMax H3", kind: "video", unit: "second", credits: 2, freeRoute: false, freeUntil: nil, note: "2K, 4-15 s; 15 s = 30 credits; the cheap video"),
            Price(service: "higgsfield", model: "MiniMax H3 Max", kind: "video", unit: "second", credits: 2.5, freeRoute: false, freeUntil: nil, note: "768p, 37.5 for 15 s"),
            Price(service: "higgsfield", model: "Seedance 2.5", kind: "video", unit: "clip", credits: 105, freeRoute: false, freeUntil: nil, note: "the site's default video model: dear (105 for one clip, 7.12.2026)"),
            Price(service: "higgsfield", model: "Seedream 5.5", kind: "image", unit: "picture", credits: 2.5, freeRoute: false, freeUntil: nil, note: "seen at 2.5 credits a picture (4.12.2026)"),
            Price(service: "higgsfield", model: "Kling v3.0", kind: "video", unit: "clip", credits: 22.5, freeRoute: false, freeUntil: nil, note: "seen at 22.5 credits a clip (5.12.2026)"),
            Price(service: "higgsfield", model: "Kling 3.0", kind: "video", unit: "clip", credits: 5, freeRoute: false, freeUntil: nil, note: "about 200 per 1,000 credits; 7-day unlimited is annual only"),
        ])

    func start(readOnly: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if let txt = try? String(contentsOfFile: dir + "/ledger.jsonl", encoding: .utf8) {
            for l in txt.split(separator: "\n") { if let r = try? JSONDecoder().decode(LedgerRow.self, from: Data(l.utf8)) { rows.append(r) } }
        }
        if let d = FileManager.default.contents(atPath: dir + "/transactions.json"), let t = try? JSONDecoder().decode([Txn].self, from: d) { txns = t }
        if let d = FileManager.default.contents(atPath: dir + "/spending.json"), let c = try? JSONDecoder().decode(SpendCfg.self, from: d) { cfg = c }
        else if !readOnly { saveCfg() }
    }
    func reloadCfg() {
        lock.lock(); defer { lock.unlock() }
        if let d = FileManager.default.contents(atPath: dir + "/spending.json"), let c = try? JSONDecoder().decode(SpendCfg.self, from: d) { cfg = c }
    }
    private func saveCfg() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(cfg) { try? d.write(to: URL(fileURLWithPath: dir + "/spending.json"), options: .atomic) }
    }

    // MARK: verbs

    func log(_ a: [String: Any]) -> (Int, [String: Any]) {
        var who = a["who"] as? String ?? "", project = a["project"] as? String ?? "", resource = ""
        if let tok = a["token"] as? String, !tok.isEmpty {
            guard let l = Engine.shared.lease(tok) else { return (404, ["error": "no such lease: log before you release (or give --who and --project)"]) }
            if who.isEmpty { who = l.who }
            if project.isEmpty { project = l.project ?? "" }
            resource = l.resource
        }
        let service = (a["service"] as? String ?? "").lowercased()
        let kind = (a["kind"] as? String ?? "").lowercased()
        guard !service.isEmpty else { return (400, ["error": "--service is required (higgsfield, suno, ...)"]) }
        guard ["image", "video", "audio", "song", "download", "voice", "other"].contains(kind) else {
            return (400, ["error": "--kind is image, video, audio, song, voice, download or other"])
        }
        guard !who.isEmpty else { return (400, ["error": "who made it? give the lease token or --who"]) }
        let r = LedgerRow(id: Engine.newId("l"), at: num(a["at"]) ?? Date().timeIntervalSince1970, service: service, kind: kind,
                          model: a["model"] as? String ?? "", count: max(1, Int(num(a["count"]) ?? 1)), credits: max(0, num(a["credits"]) ?? 0),
                          free: a["free"] as? Bool ?? false, seconds: num(a["seconds"]), note: a["note"] as? String ?? "",
                          project: project.isEmpty ? "(no project)" : project, who: who, resource: resource)
        lock.lock(); defer { lock.unlock() }
        rows.append(r)
        if let d = try? JSONEncoder().encode(r) {
            let path = dir + "/ledger.jsonl"
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(d); h.write(Data("\n".utf8)); h.closeFile() }
            else { var x = d; x.append(Data("\n".utf8)); try? x.write(to: URL(fileURLWithPath: path)) }
        }
        return (200, ["state": "logged", "id": r.id, "project": r.project, "who": r.who])
    }

    func importTxns(_ a: [String: Any]) -> (Int, [String: Any]) {
        let service = (a["service"] as? String ?? "").lowercased()
        guard !service.isEmpty else { return (400, ["error": "service missing"]) }
        var items = a["items"] as? [[String: Any]] ?? []
        if items.isEmpty, let t = a["transactions"] as? [[String: Any]] { items = t }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso2 = ISO8601DateFormatter()
        lock.lock(); defer { lock.unlock() }
        var known = Set(txns.map { $0.key })
        var added = 0, dup = 0, bad = 0
        for it in items {
            let name = it["display_name"] as? String ?? it["name"] as? String ?? ""
            let action = (it["action"] as? String ?? "").lowercased()
            let ts = it["created_at"] as? String ?? ""
            guard let date = iso.date(from: ts) ?? iso2.date(from: ts) else { bad += 1; continue }
            let raw = num(it["credits"]) ?? 0
            let credits = abs(raw)           // the connector gives spends negative (-2), grants positive: kept as amounts
            let key = "\(service)|\(ts)|\(name)|\(action)|\(raw)"
            if known.contains(key) { dup += 1; continue }
            known.insert(key)
            txns.append(Txn(key: key, service: service, name: name, credits: credits, action: action, at: date.timeIntervalSince1970))
            added += 1
        }
        txns.sort { $0.at < $1.at }
        if let d = try? JSONEncoder().encode(txns) { try? d.write(to: URL(fileURLWithPath: dir + "/transactions.json"), options: .atomic) }
        if let b = num(a["balance"]) {
            var s = cfg.services[service] ?? ServiceCfg(plan: "(set the plan)", eurPerCredit: 0, billingDay: 1, balance: nil, balanceAt: nil)
            s.balance = b; s.balanceAt = Date().timeIntervalSince1970
            cfg.services[service] = s
            saveCfg()
        }
        let un = unmatched(service: service, since: 0).filter { $0.credits > 0 && isSpend($0) }
        return (200, ["state": "imported", "added": added, "already_known": dup, "unreadable": bad, "total": txns.filter { $0.service == service }.count,
                      "unassigned_paid": un.count, "unassigned_credits": un.reduce(0) { $0 + $1.credits }])
    }

    // MARK: reading

    func kindOf(_ service: String, _ name: String) -> String {
        let n = name.lowercased()
        if let p = cfg.prices.first(where: { $0.service == service && $0.model.lowercased() == n }) { return p.kind }
        for v in ["seedance", "kling 3", "kling 2", "minimax", "hailuo", "veo", "sora", "wan ", "video", "lipsync", "motion"] where n.contains(v) { return "video" }
        for v in ["audio", "voice", "speech", "music", "song", "sound"] where n.contains(v) { return "audio" }
        return "image"
    }
    private func isSpend(_ t: Txn) -> Bool { t.action == "spend" }      // grants, deducts (plan resets) and refunds are not generations

    /// spend transactions of a service that no ledger row claims (a ledger row of N claims up to N spends of its model
    /// within 30 min before to 10 min after it, nearest first)
    private func unmatched(service: String, since: Double) -> [Txn] {
        var free = txns.enumerated().filter { $0.element.service == service && isSpend($0.element) }.map { $0.offset }
        for r in rows where r.service == service {
            var need = r.count
            let cands = free.filter { i in
                let t = txns[i]
                let nameOK = r.model.isEmpty || t.name.lowercased().contains(r.model.lowercased()) || r.model.lowercased().contains(t.name.lowercased())
                return nameOK && t.at >= r.at - 1800 && t.at <= r.at + 600
            }.sorted { abs(txns[$0].at - r.at) < abs(txns[$1].at - r.at) }
            for i in cands where need > 0 { free.removeAll { $0 == i }; need -= 1 }
        }
        return free.map { txns[$0] }.filter { $0.at >= since }
    }

    func periodStart(_ p: String, service: String = "higgsfield") -> Double {
        let cal = Calendar.current, now = Date()
        switch p {
        case "today": return cal.startOfDay(for: now).timeIntervalSince1970
        case "week":
            var c = Calendar(identifier: .iso8601); c.timeZone = .current
            return c.dateInterval(of: .weekOfYear, for: now)?.start.timeIntervalSince1970 ?? 0
        case "month":
            let day = cfg.services[service]?.billingDay ?? 1
            var comp = cal.dateComponents([.year, .month], from: now)
            comp.day = min(day, 28)
            var d = cal.date(from: comp) ?? now
            if d > now { d = cal.date(byAdding: .month, value: -1, to: d) ?? d }
            return cal.startOfDay(for: d).timeIntervalSince1970
        default: return 0
        }
    }
    private func daysToReset(_ service: String) -> Int {
        let start = periodStart("month", service: service)
        let next = Calendar.current.date(byAdding: .month, value: 1, to: Date(timeIntervalSince1970: start)) ?? Date()
        return max(0, Int(ceil(next.timeIntervalSinceNow / 86400)))
    }

    func spending(_ period: String) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let services = Set(rows.map { $0.service } + txns.map { $0.service } + Array(cfg.services.keys)).sorted()
        var out: [[String: Any]] = []
        var byProject: [String: (Double, Int)] = [:], byModel: [String: (Double, Int)] = [:], byWorker: [String: (Double, Int)] = [:]
        var unassignedAll: [[String: Any]] = []
        var wouldFree = 0, wouldFreeCredits = 0.0
        for s in services {
            let since = periodStart(period, service: s)
            let tr = txns.filter { $0.service == s && $0.at >= since }
            let lr = rows.filter { $0.service == s && $0.at >= since }
            if tr.isEmpty && lr.isEmpty && cfg.services[s]?.balance == nil { continue }
            var counts: [String: Int] = [:]
            var freeN = 0, paidN = 0
            var credits = 0.0
            let truth = !tr.isEmpty
            if truth {
                for t in tr where isSpend(t) {
                    counts[kindOf(s, t.name), default: 0] += 1
                    if t.credits > 0 { paidN += 1 } else { freeN += 1 }
                    credits += t.credits
                    if t.credits > 0, let p = cfg.prices.first(where: { $0.service == s && $0.model.lowercased() == t.name.lowercased() }),
                       p.freeRoute, let until = p.freeUntil, Ledger.day(until) > t.at, Ledger.day(p.freeFrom ?? "2000-01-01") - 86400 <= t.at { wouldFree += 1; wouldFreeCredits += t.credits }
                }
                for t in tr where t.action == "refund" { credits -= t.credits }
            } else {
                for r in lr {
                    counts[r.kind, default: 0] += r.count
                    if r.free { freeN += r.count } else { paidN += r.count }
                    credits += r.credits
                }
            }
            if !truth {
                for r in lr where !r.free && r.credits > 0 {
                    if let p = cfg.prices.first(where: { $0.service == s && $0.model.lowercased() == r.model.lowercased() }),
                       p.freeRoute, let until = p.freeUntil, Ledger.day(until) > r.at, Ledger.day(p.freeFrom ?? "2000-01-01") - 86400 <= r.at { wouldFree += r.count; wouldFreeCredits += r.credits }
                }
            }
            for r in lr {
                func add(_ d: inout [String: (Double, Int)], _ k: String) { let o = d[k] ?? (0, 0); d[k] = (o.0 + r.credits, o.1 + r.count) }
                add(&byProject, r.project); add(&byModel, r.model.isEmpty ? "(\(s))" : r.model); add(&byWorker, r.who)
            }
            let un = unmatched(service: s, since: since).filter { $0.credits > 0 }
            if !un.isEmpty {
                let c = un.reduce(0) { $0 + $1.credits }
                let o = byProject["UNASSIGNED"] ?? (0, 0); byProject["UNASSIGNED"] = (o.0 + c, o.1 + un.count)
                unassignedAll += un.map { ["service": s, "name": $0.name, "credits": $0.credits, "at": $0.at] }
            }
            let sc = cfg.services[s]
            var d: [String: Any] = ["service": s, "source": truth ? "service transactions" : "ledger", "counts": counts,
                                    "free": freeN, "paid": paidN, "credits": credits,
                                    "euros": credits * (sc?.eurPerCredit ?? 0), "eur_per_credit": sc?.eurPerCredit ?? 0,
                                    "plan": sc?.plan ?? "", "days_to_reset": daysToReset(s)]
            if let b = sc?.balance { d["balance"] = b; d["balance_at"] = sc?.balanceAt ?? 0 }
            out.append(d)
        }
        func table(_ d: [String: (Double, Int)]) -> [[String: Any]] {
            d.sorted { $0.value.0 > $1.value.0 || ($0.value.0 == $1.value.0 && $0.value.1 > $1.value.1) }
             .map { ["name": $0.key, "credits": $0.value.0, "count": $0.value.1] }
        }
        return ["period": period, "services": out, "by_project": table(byProject), "by_model": table(byModel), "by_worker": table(byWorker),
                "unassigned": unassignedAll, "would_have_been_free": ["count": wouldFree, "credits": wouldFreeCredits],
                "prices": cfg.prices.map { ["service": $0.service, "model": $0.model, "kind": $0.kind, "unit": $0.unit, "credits": $0.credits,
                                            "free_route": $0.freeRoute, "free_until": $0.freeUntil ?? "", "free_from": $0.freeFrom ?? "", "note": $0.note] as [String: Any] }]
    }

    func csv() -> String {
        lock.lock(); defer { lock.unlock() }
        let f = ISO8601DateFormatter()
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var out = "source,at,service,kind,model,count,credits,free,seconds,project,who,resource,note\n"
        for r in rows {
            out += ["ledger", f.string(from: Date(timeIntervalSince1970: r.at)), r.service, r.kind, q(r.model), "\(r.count)", "\(r.credits)",
                    r.free ? "yes" : "no", r.seconds.map { "\($0)" } ?? "", q(r.project), q(r.who), r.resource, q(r.note)].joined(separator: ",") + "\n"
        }
        for t in txns {
            out += ["service", f.string(from: Date(timeIntervalSince1970: t.at)), t.service, kindOf(t.service, t.name), q(t.name), "1", "\(t.credits)",
                    t.credits == 0 ? "yes" : "no", "", "", "", "", t.action].joined(separator: ",") + "\n"
        }
        return out
    }

    static func day(_ s: String) -> Double {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return (f.date(from: s)?.timeIntervalSince1970 ?? 0) + 86400
    }
    private func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
}
