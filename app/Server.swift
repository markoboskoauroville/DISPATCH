// Server.swift: the local API on 127.0.0.1:8842 (Network.framework). Bound to the loopback address only, so no other
// machine can reach it; a caller that is not loopback is refused anyway, and so is any request that carries an Origin
// header (a web page in a browser trying to reach localhost). JSON in, JSON out.
//
//   GET  /health                      {"ok":true,"app":"Dispatcher (Mantra)","version":N}
//   GET  /status                      every resource: free / held / marko, holders, waiting; alarms; the front app
//   GET  /resources                   names, capacity, rule
//   GET  /history?n=50                the last n events
//   GET  /front                       the front app now
//   POST /acquire  {resource, who, what, ttl, pid, app, ticket, since}   200 granted {token...} or 202 queued {ticket, position}
//   POST /place    {token, place}   (v4: where Marko was; /release answers it back so the client puts him there again)
//   POST /renew    {token, ttl?}      POST /release {token | ticket, why?}
//   POST /ledger {token|who, service, kind, model, count, credits, free, seconds, note, project}   (v2, the Spending tab)
//   POST /import {service, items:[{display_name, credits, action, created_at}], balance?}   GET /spending?period=today|week|month|all
//   GET  /ledger.csv  {"csv": "..."}
//   POST /define   {name, capacity, rule}       POST /marko {resource|"all", on}       POST /dismiss (clears the red lines)
import Foundation
import Network

final class Server {
    static let PORT: UInt16 = 8842
    private var listener: NWListener?
    var onState: ((String) -> Void)?

    func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Server.PORT)!)
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready: self?.onState?("listening on 127.0.0.1:\(Server.PORT)"); Server.claimPort()
                case .failed(let e): self?.onState?("port \(Server.PORT) could not be opened: \(e)")
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.serve(c) }
            l.start(queue: .global(qos: .userInitiated))
            listener = l
        } catch { onState?("port \(Server.PORT) could not be opened: \(error)") }
    }

    /// written into the port registry (MANTRA_PORTS, ~/.config/mantra-ports.json) so `ports` and clients find it by name
    static func claimPort() {
        let path = NSHomeDirectory() + "/.config/mantra-ports.json"
        var d: [String: Any] = [:]
        if let data = FileManager.default.contents(atPath: path), let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { d = j }
        d["dispatcher"] = ["port": Int(PORT), "url": "http://127.0.0.1:\(PORT)", "health": "/health", "proto": "tcp",
                           "pid": Int(getpid()), "at": Int(Date().timeIntervalSince1970), "wanted": Int(PORT)]
        if let out = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) {
            let tmp = path + ".tmp"
            if FileManager.default.createFile(atPath: tmp, contents: out) { _ = rename(tmp, path) }
        }
    }

    static func loopback(_ c: NWConnection) -> Bool {
        guard case let .hostPort(host, _) = c.endpoint else { return false }
        switch host {
        case .ipv4(let a): return a.rawValue.first == 127
        case .ipv6(let a): let b = Array(a.rawValue)
            if b.count == 16 && b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }
            if b.count == 16 && b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return b[12] == 127 }
            return false
        default: return false
        }
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global(qos: .userInitiated))
        receive(c, Data())
    }

    private func receive(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self = self else { c.cancel(); return }
            var buf = acc
            if let d = data { buf.append(d) }
            if buf.count > 1 << 20 { Server.send(c, 413, ["error": "too large"]); return }
            if let (m, path, query, body, origin) = Server.parse(buf) {
                guard Server.loopback(c) else { Server.send(c, 403, ["error": "only this Mac may call the Dispatcher"]); return }
                guard !origin else { Server.send(c, 403, ["error": "requests from web pages are refused"]); return }
                let (code, out) = self.route(m, path, query, body)
                Server.send(c, code, out)
            } else if done || err != nil { c.cancel() }
            else { self.receive(c, buf) }
        }
    }

    private func route(_ m: String, _ path: String, _ q: [String: String], _ body: Data) -> (Int, Any) {
        let a = (try? JSONSerialization.jsonObject(with: body.isEmpty ? Data("{}".utf8) : body)) as? [String: Any] ?? [:]
        let e = Engine.shared
        switch (m, path) {
        case ("GET", "/health"): return (200, ["ok": true, "app": APP_NAME, "version": VERSION, "port": Int(Server.PORT), "pid": Int(getpid())])
        case ("GET", "/status"): return (200, e.status())
        case ("GET", "/resources"):
            return (200, ["resources": e.resources.map { ["name": $0.name, "capacity": $0.capacity, "rule": $0.rule, "builtin": $0.builtin] as [String: Any] }])
        case ("GET", "/history"): return (200, ["events": e.historyList(Int(q["n"] ?? "50") ?? 50)])
        case ("GET", "/front"): return (200, e.frontApp())
        case ("POST", "/acquire"): return w(e.acquire(a))
        case ("POST", "/renew"): return w(e.renew(a))
        case ("POST", "/release"): return w(e.release(a))
        case ("POST", "/define"): return w(e.define(a))
        case ("POST", "/marko"):
            let on = (a["on"] as? Bool) ?? ((a["on"] as? String).map { ["on", "true", "1", "yes"].contains($0.lowercased()) } ?? true)
            return w(e.setMarko(a["resource"] as? String ?? "", on, by: a["who"] as? String ?? "Marko"))
        case ("POST", "/place"): return w(e.setPlace(a))
        case ("POST", "/ledger"): return w(Ledger.shared.log(a))
        case ("POST", "/import"): return w(Ledger.shared.importTxns(a))
        case ("GET", "/spending"): Ledger.shared.reloadCfg(); return (200, Ledger.shared.spending(q["period"] ?? "month"))
        case ("GET", "/ledger.csv"): return (200, ["csv": Ledger.shared.csv()])
        case ("POST", "/dismiss"): e.dismissAlarms(); return (200, ["state": "dismissed"])
        default: return (404, ["error": "no such route: \(m) \(path)"])
        }
    }

    private func w(_ t: (Int, [String: Any])) -> (Int, Any) { (t.0, t.1) }

    static func parse(_ buf: Data) -> (String, String, [String: String], Data, Bool)? {
        guard let r = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buf[buf.startIndex..<r.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var len = 0
        var origin = false
        for l in lines.dropFirst() {
            let lo = l.lowercased()
            if lo.hasPrefix("content-length:") { len = Int(l.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0 }
            if lo.hasPrefix("origin:") { origin = true }
        }
        let body = buf[r.upperBound...]
        if body.count < len { return nil }
        let target = String(parts[1])
        let bits = target.split(separator: "?", maxSplits: 1)
        var q: [String: String] = [:]
        if bits.count == 2 {
            for kv in bits[1].split(separator: "&") {
                let p = kv.split(separator: "=", maxSplits: 1)
                if p.count == 2 { q[String(p[0])] = String(p[1]).removingPercentEncoding ?? String(p[1]) }
            }
        }
        return (String(parts[0]), String(bits.first ?? ""), q, Data(body.prefix(len)), origin)
    }

    static func send(_ c: NWConnection, _ code: Int, _ obj: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        let text = [200: "OK", 202: "Accepted", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 413: "Too Large"][code] ?? "Error"
        var out = Data("HTTP/1.1 \(code) \(text)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
