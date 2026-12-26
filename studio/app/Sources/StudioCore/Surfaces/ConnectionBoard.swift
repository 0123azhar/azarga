// What the studio is connected to, as the Connections page, `studio connections` and the `connections` tool show it: the agents it runs, the apps that use it
// and the tools that its agents get, each with what proves it and what is wrong.
@_spi(Internal) import SwilChainCore
import Foundation

extension Connections {
    /// What an agent's command line is called, and who makes it.
    public static func title(_ provider: String) -> (name: String, maker: String) {
        let known = ["claude": ("Claude Code", "Anthropic"), "codex": ("Codex", "OpenAI"), "gemini": ("Gemini CLI", "Google")], maker = known[Providers.adapter(provider)]?.1 ?? ""
        return known[provider] ?? (provider, maker)
    }
    static func agentKey(_ provider: String) -> String { "agent:\(provider)" }

    /// {agents, rows, offers, use, attention}. It starts nothing: what had to be asked is the last answer.
    public static func board(_ links: [JSON]? = nil, home: String = Connections.home) -> JSON {
        let rows = links ?? Connections.links(Presence.sessions(), home: home, github: nil), agents = Connections.agents()
        let wrong = (agents + rows).filter { !$0["trouble"].isNull }.map { r -> JSON in
            ["id": r["id"], "name": r["name"], "kind": r["kind"], "say": r["trouble"]["say"], "fix": r["trouble"]["fix"]]
        }
        return ["agents": .array(agents), "rows": .array(rows), "offers": .array(offers(home: home)), "use": use(home: home), "attention": .array(wrong)]
    }

    /// The command lines that the studio runs for its specialists.
    static func agents() -> [JSON] {
        let on = Set(Providers.names()), last = ConnectionCheck.last(), week = now() - 7 * 86400
        let runs = Dictionary(((try? DB.q("SELECT provider, COUNT(*) n, SUM(CASE WHEN state='done' THEN 1 ELSE 0 END) ok, MAX(started) at FROM steps WHERE started>? GROUP BY 1", week)) ?? [])
            .map { ($0["provider"].s, $0) }, uniquingKeysWith: { a, _ in a })
        return Providers.allNames().map { p in
            let cfg = Config.get("providers.\(p)"), t = title(p), look = last[agentKey(p)], keyed = Accounts.mode(p) == .key, room = (try? Quota.providerState(p)) ?? [:]
            var j: JSON = ["id": J(p), "kind": "agent", "name": J(t.name), "maker": J(t.maker), "active": .bool(on.contains(p)), "installed": .bool(!Config.findBin(p).isEmpty),
                           "adapter": J(Providers.adapter(p)), "models": cfg["models"], "model_list": J(Models.choices(p)), "account": Accounts.info(p), "look": look, "room": room, "custom": .bool(!Providers.catalog.contains(p)),
                           "runs": runs[p].map { ["n": $0["n"], "ok": $0["ok"], "at": $0["at"]] } ?? .null]
            if keyed { j["spent"] = J(Accounts.words(p)); j["used_pct"] = .double(Accounts.usedPct(p)) }
            else {
                let rows = (try? Quota.latest(cfg["pool"].s)) ?? [:]
                j["windows"] = .array(rows.sorted { $0.key < $1.key }.compactMap { win, r in
                    guard let e = try? Quota.effective(r) else { return nil }
                    return ["name": J(Quota.windowName(win)), "used": e["used_pct"], "kept": .double(Quota.reserve(win)), "resets_at": e["resets_at"], "label": e["label"]]
                })
            }
            func wrong(_ say: String, _ fix: String) { j["trouble"] = ["say": J(say), "fix": J(fix)] }
            if Config.get("providers.\(p).enabled") != false, let why = Providers.barred(p) { wrong(why, "account") }
            else if on.contains(p) {
                if !j["installed"].truthy { wrong("\(t.name) is not installed, so the studio cannot run it.", "install") }
                else if keyed, look["ok"] == false || room["reason"].s.contains("not in the Keychain") { wrong("Its API key is not in the Keychain.", "account") }
                else if look["ok"] == false { wrong("\(t.name) is not signed in.", "signin") }
                else if let gone = missing(p) { wrong("Your API key cannot use \(gone).", "account") }
            }
            return j
        }
    }

    /// A chosen model that the list of an API key does not have. Short names (`opus`) are the command line's own and are in no list.
    private static func missing(_ provider: String) -> String? {
        let listed = Accounts.info(provider)["models"].strings, chosen = Config.get("providers.\(provider).models").obj.values.map(\.s)
        guard Accounts.mode(provider) == .key, !listed.isEmpty else { return nil }
        return chosen.sorted().first { m in m.contains("-") && !listed.contains(m) && !listed.contains { $0.hasPrefix(m) } }
    }

    /// Asks each agent's command line for its version and login, and keeps the answers. `after`: only those not asked for so many seconds.
    @discardableResult
    public static func lookAtAgents(_ only: [String]? = nil, after age: Double = 0) -> JSON {
        let last = age > 0 ? ConnectionCheck.last() : [:], names = (only ?? Providers.allNames()).filter { now() - last[agentKey($0)]["at"].dbl >= age }, lock = NSLock()
        guard !names.isEmpty else { return [:] }
        var out: [String: JSON] = [:]
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            let r = Accounts.look(names[i])
            lock.withLock { out[names[i]] = r }
        }
        try? DB.kvChange(ConnectionCheck.key) { for (p, r) in out { $0[agentKey(p)] = r } }
        return .object(out)
    }

    /// One word for a row: needs you, live, ready, off or absent.
    public static func word(_ r: JSON) -> String {
        if !r["trouble"].isNull { return "needs you" }
        if r["kind"].s == "agent" { return !r["active"].truthy ? "off" : r["room"]["eligible"].truthy ? "ready" : "waits" }
        if r["kind"].s == "remote" { return r["state"].s == "on" ? "live" : r["active"].truthy ? "ready" : "off" }
        if !r["active"].truthy { return r["found"] == false ? "absent" : "off" }
        return r["live"].int > 0 ? "live" : r["kind"].s == "server" && r["state"].s == "none" ? "absent" : "ready"
    }

    /// One line about a row: what is wrong, else what is known to work.
    public static func line(_ r: JSON) -> String {
        if !r["trouble"].isNull { return r["trouble"]["say"].s }
        if r["kind"].s == "agent" {
            let look = r["look"], room = r["room"]
            let who = look.isNull ? (r["installed"].truthy ? "installed" : "not installed") : look["say"].s
            let until = room["until"].dbl > now() ? ", until \(AppState.when(room["until"].dbl))" : ""
            return r["active"].truthy && !room["eligible"].truthy ? "\(who) · \(room["reason"].s)\(until)" : who
        }
        if r["kind"].s == "remote" { return r["detail"].s }
        if r["live"].int > 0 { return r["detail"].s }
        guard r["active"].truthy else { return r["found"] == false ? "not on this Mac" : "not connected" }
        return r["check"].isNull ? (r["kind"].s == "client" ? "connected, not checked yet" : r["detail"].s) : "\(r["check"]["say"].s), checked \(AppState.when(r["check"]["at"].dbl))"
    }

    /// The board as text, one line for each connection.
    static func text(_ b: JSON) -> [String] {
        func row(_ r: JSON, _ kind: String) -> String { [r["id"].s, kind, word(r), line(r)].enumerated().map { $0 < 3 ? $1.padding(toLength: [16, 6, 10][$0], withPad: " ", startingAt: 0) : $1 }.joined(separator: " ") }
        let offers = b["offers"].arr.filter { $0["found"].truthy }.map { $0["id"].s }, rows = b["rows"].arr
        return b["agents"].arr.map { row($0, "agent") } + rows.filter { $0["kind"].s == "client" }.map { row($0, "app") } + rows.filter { $0["kind"].s == "server" }.map { row($0, "tools") }
            + (offers.isEmpty ? [] : ["on this Mac and not connected: \(offers.joined(separator: ", ")) (connections on ID)"])
    }

    /// What `studio connections`, the owner tool and the page do: list, check, repair, on, off. Returns whether it went well, a headline and lines.
    /// An app and an agent can have the same id: `app:codex` and `agent:codex` name one of them.
    public static func act(_ action: String, _ named: String) throws -> (ok: Bool, head: String, rows: [String]) {
        let parts = named.split(separator: ":", maxSplits: 1).map(String.init), only = parts.count > 1 && ["app", "agent"].contains(parts[0]) ? parts[0] : "", id = only.isEmpty ? named : parts[1]
        let isAgent = only != "app" && Providers.allNames().contains(id), app = only == "agent" ? nil : get(id)
        switch action {
        case "", "list":
            let b = board(), n = b["attention"].arr.count
            return (true, n == 0 ? "connections: nothing needs you" : "connections: \(n) need\(n == 1 ? "s" : "") you", text(b))
        case "check":
            guard !id.isEmpty else {
                async(lookAtAgents(), ConnectionCheck.runAll())
                let b = board(), bad = b["attention"].arr
                return (bad.isEmpty, bad.isEmpty ? "Every connection in use answers" : "\(bad.count) of the connections in use \(bad.count == 1 ? "does" : "do") not work", text(b))
            }
            guard app != nil || isAgent else { throw StudioError.value("no connection \(id); `list` shows them") }
            let look = isAgent ? lookAtAgents([id])[id] : .null, r = app != nil ? ConnectionCheck.run(id) : .null
            let said = (isAgent ? ["\(title(id).name), the agent: \(look["say"].s)\(look["version"].s.isEmpty ? "" : ", version \(look["version"].s)")"] : [])
                + (app.map { ["\($0["name"].s)\($0["kind"].s == "client" ? ", the app" : ""): \(r["say"].s) (\(r["ms"].int) ms)"] } ?? [])
            return ((look.isNull || look["ok"].truthy) && (r.isNull || r["ok"].truthy), said[0], Array(said.dropFirst()))
        case "repair", "on", "off":
            guard !id.isEmpty else { throw StudioError.value("\(action) needs the id of a connection; `list` shows them") }
            if only == "agent" || (only.isEmpty && isAgent && app == nil && Harness.named(id) == nil) {
                guard isAgent, action != "repair" else { throw StudioError.value(isAgent ? "an agent is not repaired; `check` says what it needs" : "no agent \(id); `list` shows them") }
                if action == "on" { try Models.onboard(id) } else { try Models.removeProvider(id) }
                return (true, action == "on" ? "\(title(id).name) gets work" : "\(title(id).name) gets no more work", [])
            }
            let r = get(id) == nil && action != "off" ? addClient(preset: id) : setActive(id, action != "off"), said = r.replacingOccurrences(of: #"^(OK|FAIL) "#, with: "", options: .regularExpression)
            guard r.hasPrefix("OK"), action != "off" else { return (r.hasPrefix("OK"), said, []) }
            let c = ConnectionCheck.run(id), h = Harness.named(id)
            return (c["ok"].truthy, "\(get(id)?["name"].s ?? id): \(c["say"].s)", h.map { ["\($0.again), so that \($0.name) reads the entry"] } ?? [])
        default: throw StudioError.value("unknown action \(action): list, check, repair, on, off")
        }
    }
    private static func async(_ a: @autoclosure @escaping () -> Any, _ b: @autoclosure @escaping () -> Any) {
        DispatchQueue.concurrentPerform(iterations: 2) { _ = $0 == 0 ? a() : b() }
    }

    /// `studio connections …`. A key is asked for without showing it, or read from a pipe; it is never an argument, which other programs could see.
    static func command(_ words: [String], url: String?, limit: String?, key: () -> String) throws -> (ok: Bool, head: String, rows: [String]) {
        let action = words.first ?? "list", id = words.count > 1 ? words[1] : ""
        guard ["key", "plan", "forget", "limit"].contains(action) else { return try act(action, id) }
        guard Providers.allNames().contains(id) else { throw StudioError.value("\(action) needs a provider: \(Providers.allNames().joined(separator: ", "))") }
        func number(_ s: String?) throws -> Double {
            guard let s else { return Accounts.info(id)["limit"].dbl }
            return try Accounts.limit(typed: s)
        }
        switch action {
        case "key":
            let text = key(), most = try number(limit)
            if text.isEmpty, Accounts.info(id)["hint"].str != nil {
                guard url == nil else { throw StudioError.value("another gateway needs its key; the one that is kept belongs to its address") }
                if limit != nil { try Accounts.setLimit(id, most) }
                try Accounts.useKey(id)
            } else {                                                // a new key goes where the old one went, unless another address is given
                try Accounts.use(key: text, for: id, url: url.map { $0 == "none" ? "" : $0 } ?? Accounts.info(id)["url"].s, limit: most)
            }
        case "plan": try Accounts.usePlan(id)
        case "forget": try Accounts.forget(id)
        default: try Accounts.setLimit(id, try number(words.count > 2 ? words[2] : limit))
        }
        let info = Accounts.info(id), keyed = Accounts.mode(id) == .key
        lookAtAgents([id])
        return (true, keyed ? "\(id) runs on your API key \(info["hint"].s)" : "\(id) runs on the plan its command line is signed in to",
                !keyed ? [] : [info["checked"].truthy ? "the key was checked: \(info["models"].arr.count) models" : "the gateway has no list of models, so nobody checked the key",
                               info["limit"].dbl > 0 ? "no new run starts after \(Accounts.amount(info["limit"].dbl, id)) in a month" : "no monthly limit (studio connections limit \(id) AMOUNT)"])
    }
}
