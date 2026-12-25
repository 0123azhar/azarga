@_spi(Internal) import SwilChainCore
import Foundation

/// Every Home connection in one registry: built-in ones (studio defaults) and ones the owner adds.
/// - client: an app that uses the studio. Active = its MCP config holds a `game-studio` entry (so `studio connect` stays in step).
/// - server: an MCP server the studio's agents use. Active = flag; built-in `github` and `xcode-tools` gate the bridges.
/// Config `connections` stores added records and edits of built-ins (same id wins); `connections_hidden` lists deleted built-ins.
public enum Connections {
    /// The folder with the settings of the other apps. The tests have one of their own, so that none of them reaches the owner's apps.
    public static var home = NSHomeDirectory()

    static let builtins: [JSON] = ["vscode", "claude-desktop", "claude-code", "codex", "xcode"].compactMap(Harness.named).map { h in
        merged(h.record, h.id == "xcode" ? ["builtin": true, "pair": "xcode-tools"] : ["builtin": true])
    } + [
        ["id": "github", "kind": "server", "name": "GitHub", "builtin": true, "active": true,
         "how": "Studio starts github-mcp-server (stdio, your gh token) on first use", "users": "studio + agents"],
        ["id": "xcode-tools", "kind": "server", "name": "Xcode tools", "builtin": true, "active": true, "pair": "xcode",
         "how": "Studio starts xcrun mcpbridge (stdio) on first use", "users": "studio + agents"],
        ["id": "vscode-tools", "kind": "server", "name": "VS Code tools", "builtin": true, "active": true, "pair": "vscode",
         "how": "Game Studio MCP extension serves each VS Code window (studio vscode-ext)", "users": "studio + agents"],
    ]

    /// Apps that can be added (presets); deleted built-in clients come back through this list too.
    public static let presets: [(id: String, name: String, path: String, key: String, match: String)] = Harness.all.filter { h in !builtins.contains { $0["id"].s == h.id } }
        .map { ($0.id, $0.name, $0.files[0], $0.key, $0.match) }

    /// The apps of the catalogue that are not in the list, and whether each is on this Mac.
    static func offers(home: String = Connections.home) -> [JSON] {
        let have = Set(all().map { $0["id"].s })
        return Harness.all.filter { !have.contains($0.id) }.map { ["id": J($0.id), "name": J($0.name), "maker": J($0.maker), "found": .bool(Harness.found($0, home))] }
    }

    /// Presets not currently in the registry (including deleted built-ins).
    public static func addable() -> [(id: String, name: String)] {
        let have = Set(all().map { $0["id"].s })
        let hiddenBuiltins = builtins.filter { $0["kind"].s == "client" && !have.contains($0["id"].s) }.map { ($0["id"].s, $0["name"].s) }
        return hiddenBuiltins.map { (id: $0.0, name: $0.1) } + presets.filter { !have.contains($0.id) }.map { (id: $0.id, name: $0.name) }
    }

    static func saved() -> [JSON] { Config.get("connections").arr }
    static func hidden() -> Set<String> { Set(Config.get("connections_hidden").strings) }

    /// The registry: built-ins (with edits) not deleted, then added ones.
    public static func all() -> [JSON] {
        let s = saved(), h = hidden()
        var out = builtins.filter { !h.contains($0["id"].s) }.map { b in s.first { $0["id"].s == b["id"].s }.map { merged(b, $0) } ?? b }
        out += s.filter { r in !builtins.contains { $0["id"].s == r["id"].s } }
        return out
    }

    public static func get(_ id: String) -> JSON? { all().first { $0["id"].s == id } }

    static func merged(_ a: JSON, _ b: JSON) -> JSON { var o = a.obj; for (k, v) in b.obj { o[k] = v }; return .object(o) }

    static func store(_ c: JSON) throws {
        try save(saved().filter { $0["id"].s != c["id"].s } + [c])
        try Config.set("connections_hidden", J(hidden().subtracting([c["id"].s]).sorted()))
    }

    static func save(_ list: [JSON]) throws { try Config.set("connections", .array(list)) }

    /// Keep a changed record and say so.
    private static func store(_ c: JSON, _ done: String) -> String {
        do { try store(c); return "OK \(c["name"].s)\(done)" } catch { return "FAIL \(c["name"].s): \(error)" }
    }

    /// The id that a name gets.
    public static func slug(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }).split(separator: "-").joined(separator: "-")
    }

    static func expand(_ p: String, _ home: String) -> String { p.hasPrefix("~/") ? Files.join(home, String(p.dropFirst(2))) : p }

    /// The config file of an app: of several names it may have, the one that is there.
    static func file(_ c: JSON, _ home: String) -> String {
        let h = Harness.named(c["id"].s), names = h?.files.first == c["path"].s ? h!.files : [c["path"].s], paths = names.map { expand($0, home) }
        return paths.first { FileManager.default.fileExists(atPath: $0) } ?? paths[0]
    }
    private static func form(_ c: JSON) -> Harness.Form { c["key"].s == "toml" ? .toml : Harness.named(c["id"].s)?.form ?? .typed }
    /// The names that lead to the entry. A dot leads deeper into the file for an app that the catalogue describes so, or where the file is like that: else
    /// it belongs to the name ("amp.mcpServers"). opencode's first version listed its servers directly under `mcp`; `old` says so for a file without any.
    private static func place(_ c: JSON, _ text: String, old: () -> Bool = { false }) -> [String] {
        let key = c["key"].s, names = key.split(separator: ".").map(String.init)
        if form(c) == .opencode {
            let mcp = ConfigFile.value(text, ["mcp"])?.obj ?? [:]
            if mcp["servers"] == nil, mcp.isEmpty ? old() : mcp.values.contains(where: { !$0["type"].s.isEmpty }) { return ["mcp", Harness.entryName] }
        }
        let deeper = Harness.named(c["id"].s)?.key == key || (names.count > 1 && ConfigFile.value(text, [key]) == nil && ConfigFile.value(text, [names[0]]) != nil)
        return (deeper ? names : [key]) + [Harness.entryName]
    }

    /// Write (or remove) the studio entry in a client app's MCP config.
    static func writeClient(_ c: JSON, remove: Bool, studio: String, home: String) throws -> String {
        let p = file(c, home), label = firstNonEmpty(c["label"].s, c["name"].s)
        if remove, !FileManager.default.fileExists(atPath: p) { return "skip \(label): not installed" }
        try ConfigFile.change(p) { text in
            do {
                if form(c) == .toml {
                    let off = ConfigFile.tomlValue(text, Harness.table, "enabled") == .bool(false)
                    return try ConfigFile.toml(text, Harness.table, to: remove ? nil : Harness.keys(studio) + (off ? [.init("enabled", "true")] : []))
                }
                let at = place(c, text, old: { !remove && Harness.oldOpencode() })
                if remove { return try ConfigFile.json(text, at, to: nil) }                 // not `remove ? nil : …`, which is the value null
                return try ConfigFile.json(text, at, to: Harness.entry(form(c), studio, over: ConfigFile.value(text, at)))
            } catch { throw StudioError.value("\(p): \(error)") }
        }
        return "OK \(label): game-studio \(remove ? "removed" : "connected")"
    }

    /// What an app's entry starts.
    struct Entry { let command: String, args: [String], env: [String: String], on: Bool }
    private static let lock = NSLock()
    private static var texts: [String: (stamp: String, entry: Entry?, readable: Bool)] = [:]

    /// The studio's entry in an app's config, and whether that file could be read at all. Kept until the file changes: Home asks every few seconds, and
    /// Claude Code's file has hundreds of kilobytes.
    private static func read(_ c: JSON, _ home: String) -> (entry: Entry?, readable: Bool) {
        let p = file(c, home), key = p + "|" + c["key"].s, a = try? FileManager.default.attributesOfItem(atPath: (p as NSString).resolvingSymlinksInPath)
        guard let a else { return (nil, true) }
        let stamp = "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(a[.size] ?? 0) \(a[.systemFileNumber] ?? 0)"
        if let kept = lock.withLock({ texts[key] }), kept.stamp == stamp { return (kept.entry, kept.readable) }
        var entry: Entry?, readable = false
        if let text = Files.read(p) {
            if form(c) == .toml {
                readable = true
                func v(_ k: String) -> JSON? { ConfigFile.tomlValue(text, Harness.table, k) }
                if let command = v("command")?.str { entry = Entry(command: command, args: v("args")?.strings ?? [], env: [:], on: v("enabled") != .bool(false)) }
            } else {
                readable = ConfigFile.value(text, []) != nil
                if let e = ConfigFile.value(text, place(c, text)), case .object = e {
                    let words = e["command"].str.map { [$0] + e["args"].strings } ?? e["command"].strings
                    entry = Entry(command: words.first ?? "", args: Array(words.dropFirst()), env: e["env"].obj.mapValues(\.s), on: !e["disabled"].truthy && e["enabled"] != .bool(false))
                }
            }
        }
        lock.withLock { texts[key] = (stamp, entry, readable) }
        return (entry, readable)
    }
    static func launch(_ c: JSON, home: String) -> Entry? { read(c, home).entry }

    /// What keeps an app from reaching this studio, as far as its config tells; nothing is started. fix: repair (write the entry again) or open (its owner's).
    static func trouble(_ c: JSON, home: String, studio: String) -> (say: String, fix: String)? {
        let (entry, readable) = read(c, home), name = c["name"].s
        guard readable else { return ("Its config file cannot be read. \(name) may not start with it either.", "open") }
        guard let e = entry else { return nil }
        if !e.on { return ("The studio is switched off inside \(name).", "repair") }
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let path = e.command.contains("/") ? e.command : Sh.which(e.command) ?? e.command
        guard Files.executable(path) else { return ("It starts a studio that is no longer there.", "repair") }
        return real(path) == real(studio) ? nil : ("It starts another copy of the studio.", "repair")
    }

    /// Does the client's config hold the studio entry right now?
    public static func configured(_ c: JSON, home: String = Connections.home) -> Bool { launch(c, home: home) != nil }

    /// Write the entry again as this studio needs it; what the owner added to it stays.
    public static func repair(_ id: String, studio: String = Config.studioBin(), home: String = Connections.home) -> String { setActive(id, true, studio: studio, home: home) }

    /// Calls of the owner tools and of the studio's bridges in the last days: which connection was used, how often, and how many calls failed.
    static func use(days: Double = 7, home: String = Connections.home) -> JSON {
        let rows = (try? DB.q("SELECT ref, COALESCE(json_extract(data,'$.client'),'') app, COUNT(*) n, SUM(CASE WHEN json_extract(data,'$.ok') THEN 0 ELSE 1 END) bad, MAX(ts) at "
                              + "FROM audit WHERE event='mcp.call' AND ts>? GROUP BY 1,2", now() - days * 86400)) ?? []
        let bridges = ["github_": "github", "xcode_": "xcode-tools", "vscode_": "vscode-tools"], apps = all().filter { $0["kind"].s == "client" }
        var out: [String: JSON] = [:]
        func add(_ id: String, _ r: JSON) {
            let o = out[id] ?? [:]
            out[id] = ["calls": J(o["calls"].int + r["n"].int), "failed": J(o["failed"].int + r["bad"].int), "at": .double(max(o["at"].dbl, r["at"].dbl))]
        }
        for r in rows {
            if let b = bridges.first(where: { r["ref"].s.hasPrefix($0.key) }) { add(b.value, r) }
            if !r["app"].s.isEmpty, let c = apps.first(where: { fits($0, r["app"].s) }) { add(c["id"].s, r) }
        }
        return .object(out)
    }
    private static func fits(_ c: JSON, _ client: String) -> Bool { c["match"].s.split(separator: "|").contains { client.lowercased().contains($0) } }

    public static func isActive(_ id: String, home: String = Connections.home) -> Bool {
        guard let c = get(id) else { return false }
        return c["kind"].s == "client" ? configured(c, home: home) : c["active"].optBool ?? true
    }

    // ---------------------------------------------------------------- actions (all return "OK …" / "FAIL …")

    /// Add an app that uses the studio: a preset / deleted built-in id, or name + config path (+ servers key, client-name match).
    /// Defaults of an addable app (built-in or preset): name, MCP config path, servers key, client match.
    public static func template(_ id: String) -> (name: String, path: String, key: String, match: String)? {
        if let b = builtins.first(where: { $0["id"].s == id }) { return (b["name"].s, b["path"].s, b["key"].s, b["match"].s) }
        return presets.first { $0.id == id }.map { ($0.name, $0.path, $0.key, $0.match) }
    }

    public static func addClient(preset: String = "", name: String = "", path: String = "", key: String = "mcpServers", match: String = "",
                                 studio: String = Config.studioBin(), home: String = Connections.home) -> String {
        var c: JSON
        if let b = builtins.first(where: { $0["id"].s == preset }) { c = b }
        else if let h = Harness.named(preset) { c = h.record
        } else {
            guard !name.trimmed.isEmpty, !path.trimmed.isEmpty else { return "FAIL give the app a name and its MCP config file" }
            c = ["kind": "client", "id": J(slug(name)), "name": J(name.trimmed), "path": J(path.trimmed), "key": J(key.isEmpty ? "mcpServers" : key),
                 "match": J(match.isEmpty ? name.lowercased() : match.lowercased()),
                 "ai": J("model chosen in \(name.trimmed)"), "how": J("\(name.trimmed) starts the studio server (stdio)")]
        }
        do {
            let r = try writeClient(c, remove: false, studio: studio, home: home)
            do { try store(c) } catch { _ = try? writeClient(c, remove: true, studio: studio, home: home); throw error }    // not in this list: not in the app either
            return r
        } catch { return "FAIL \(c["name"].s): \(error)" }
    }

    /// Add an MCP server for the studio's agents: a command line (stdio) or an http(s) URL. `secrets`: variables or headers for the Keychain (`keep`).
    public static func addServer(name: String, target: String, env: [String: String] = [:], id: String? = nil, secrets: [String: String]? = nil) -> String {
        let n = id ?? slug(name), t = target.trimmed
        guard !n.isEmpty, !t.isEmpty else { return "FAIL give the server a name and a command or URL" }
        guard !["studio", "game-studio"].contains(n), id != nil || get(n)?["builtin"].truthy != true else { return "FAIL \(n) is reserved" }
        var s: JSON = ["kind": "server", "id": J(n), "name": J(name.trimmed), "env": J(env), "active": .bool(get(n)?["active"].optBool ?? true)]
        if t.hasPrefix("http://") || t.hasPrefix("https://") { s["url"] = J(t) }
        else { let parts = words(t); s["command"] = J(parts.first ?? t); s["args"] = J(Array(parts.dropFirst())) }
        do { return store(try keep(secrets, of: s), ": agents get its tools from their next run") } catch { return "FAIL \(name.trimmed): \(error)" }
    }

    /// Deactivate or reactivate without deleting: a client loses/regains its config entry, a server is skipped/used.
    public static func setActive(_ id: String, _ on: Bool, studio: String = Config.studioBin(), home: String = Connections.home) -> String {
        guard var c = get(id) else { return "FAIL unknown connection \(id)" }
        if c["kind"].s == "client" {
            do { return try writeClient(c, remove: !on, studio: studio, home: home) } catch { return "FAIL \(c["name"].s): \(error)" }
        }
        c["active"] = .bool(on)
        return store(c, on ? " activated" : " deactivated")
    }

    /// Change a connection's settings. Client: name, path, key, match (moves the entry when active). Server: name, target.
    public static func update(_ id: String, _ f: [String: String], secrets: [String: String]? = nil, studio: String = Config.studioBin(), home: String = Connections.home) -> String {
        guard let old = get(id) else { return "FAIL unknown connection \(id)" }
        if old["kind"].s == "server" {
            if old["builtin"].truthy { return "FAIL \(old["name"].s) is built in: it can be deactivated, not reconfigured" }
            return addServer(name: f["name"] ?? old["name"].s, target: f["target"] ?? target(old), env: old["env"].obj.mapValues { $0.s }, id: id, secrets: secrets)
        }
        var c = old
        for k in ["name", "path", "key", "match"] { if let v = f[k]?.trimmed, !v.isEmpty { c[k] = J(k == "match" ? v.lowercased() : v) } }
        let wasOn = configured(old, home: home)
        do {
            if wasOn, c["path"].s != old["path"].s || c["key"].s != old["key"].s {
                _ = try writeClient(old, remove: true, studio: studio, home: home)
                _ = try writeClient(c, remove: false, studio: studio, home: home)
            }
            return store(c, " saved")
        } catch { return "FAIL \(c["name"].s): \(error)" }
    }

    /// Delete: a client loses its config entry; a built-in is hidden (re-add it from Add connection), an added one is forgotten.
    public static func delete(_ id: String, studio: String = Config.studioBin(), home: String = Connections.home) -> String {
        guard let c = get(id) else { return "FAIL unknown connection \(id)" }
        do {
            if c["kind"].s == "client" { _ = try writeClient(c, remove: true, studio: studio, home: home) }    // forgotten here, it would still start the studio
            for name in secretNames(c) { try Secrets.write(account(id, name), nil) }
            try save(saved().filter { $0["id"].s != id })
            if c["builtin"].truthy { try Config.set("connections_hidden", J(hidden().union([id]).sorted())) }
            return "OK \(c["name"].s) deleted"
        } catch { return "FAIL \(c["name"].s): \(error)" }
    }

    /// Command line or URL of a server record, so that `words` reads it back.
    public static func target(_ c: JSON) -> String {
        guard c["url"].s.isEmpty else { return c["url"].s }
        return ([c["command"].s] + c["args"].strings).map { w in !w.isEmpty && w.allSatisfy({ !$0.isWhitespace && !"\"'\\".contains($0) }) ? w : "'" + w.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }

    /// The words of a command line as a shell takes them: quotes and backslashes keep spaces in a word.
    static func words(_ line: String) -> [String] {
        var out: [String] = [], word: String?, quote: Character?, escaped = false
        for c in line {
            if escaped { word = (word ?? "") + String(c); escaped = false }
            else if c == "\\", quote != "'" { escaped = true; word = word ?? "" }
            else if let q = quote { if c == q { quote = nil } else { word = (word ?? "") + String(c) } }
            else if c == "\"" || c == "'" { quote = c; word = word ?? "" }
            else if c.isWhitespace { if let w = word { out.append(w) }; word = nil }
            else { word = (word ?? "") + String(c) }
        }
        return out + (word.map { [$0] } ?? [])
    }

    /// Added, active MCP servers for agent runs. One whose secret is gone is left out: a command line may refuse the whole run for it.
    public static func servers() -> [JSON] {
        all().filter { $0["kind"].s == "server" && !$0["builtin"].truthy && $0["active"].optBool != false && missing($0).isEmpty }.map(named)
    }

    /// What the studio assumes about the tools behind its built-in servers. These are fixed per studio version (not editable).
    static let serverAssumptions: [String: String] = [
        "github": "command `github-mcp-server stdio --toolsets repos,issues,pull_requests,actions` · token from `gh auth token` or $GITHUB_PERSONAL_ACCESS_TOKEN",
        "xcode-tools": "command `xcrun mcpbridge` (Xcode 26.3 or newer) · Xcode asks once to approve the studio",
        "vscode-tools": "extension id `game-studio.studio-mcp` in ~/.vscode/extensions · installed with VS Code's `code` command",
    ]
    static let knownKeys = ["mcpServers", "servers", "context_servers"]

    /// A JSON client config that exists, lacks the assumed servers key and holds another known one: a sign the app changed its format.
    static func otherServersKey(_ c: JSON, home: String) -> String? {
        guard c["key"].s != "toml", let o = JSON.parse(Files.read(expand(c["path"].s, home)) ?? "")?.obj, o[c["key"].s] == nil else { return nil }
        return knownKeys.first { $0 != c["key"].s && o[$0] != nil }
    }

    /// Client names of live sessions that no connection expects: an app that renamed itself, or one not added yet.
    public static func unmatched(_ sessions: [JSON] = Presence.sessions()) -> [String] {
        let keys = all().filter { $0["kind"].s == "client" }.flatMap { $0["match"].s.split(separator: "|").map(String.init) }.filter { !$0.isEmpty }
        let names = sessions.map { $0["client"].s }.filter { n in !n.isEmpty && !keys.contains { n.lowercased().contains($0) } }
        return Array(Set(names)).sorted()
    }

    /// Hub/list rows: id, name, kind, builtin, pair (a server's app on the other side: both directions), active, state (on live / off ready / none inactive or missing), detail.
    /// Also `trouble` (what is wrong and how it is put right), `check` (the last answer, while it is about this entry), `found` (the app is on this Mac).
    static func links(_ sessions: [JSON], home: String, github: String?, studio: String = Config.studioBin()) -> [JSON] {
        let checks = ConnectionCheck.last()
        /// Row `j` with the last answer for it, which is a trouble when it was a no. `used`: when something last connected; a no from before that is out of date.
        func seen(_ j: JSON, _ c: JSON, _ entry: Entry?, used: Double) -> JSON {
            let last = checks[c["id"].s]
            guard !last.isNull, last["mark"].s == ConnectionCheck.mark(c, entry), last["ok"].truthy || last["at"].dbl >= used else { return j }
            var j = j
            j["check"] = last
            if j["trouble"].isNull, !last["ok"].truthy { j["trouble"] = ["say": last["say"], "fix": "check"] }
            return j
        }
        return all().map { c in
            var j: JSON = ["id": c["id"], "name": c["name"], "kind": c["kind"], "builtin": .bool(c["builtin"].truthy), "pair": c["pair"],
                           "ai": c["ai"], "how": J(c["how"].str ?? (c["url"].s.isEmpty ? "each agent CLI starts it (stdio)" : "agents call it over HTTP")),
                           "users": J(c["users"].str ?? "agents")]
            if c["kind"].s == "client" {
                let keys = c["match"].s.split(separator: "|").map(String.init)
                let live = sessions.filter { s in keys.contains { s["client"].s.lowercased().contains($0) } }
                let entry = launch(c, home: home), on = entry != nil, h = Harness.named(c["id"].s)
                let installed = h.map { Harness.found($0, home) } ?? FileManager.default.fileExists(atPath: (expand(c["path"].s, home) as NSString).deletingLastPathComponent)
                j["found"] = .bool(installed); j["maker"] = J(h?.maker ?? ""); j["again"] = J(h?.again ?? "Start it again"); j["live"] = J(live.count); j["file"] = J(file(c, home))
                j["app"] = J(h.flatMap { Harness.app($0, home) } ?? ""); j["rules"] = J(Harness.rules(c["id"].s).first { Files.exists($0) } ?? "")
                if let t = trouble(c, home: home, studio: studio), on || t.fix == "open" { j["trouble"] = ["say": J(t.say), "fix": J(t.fix)] }
                j["active"] = .bool(on)
                j["state"] = J(!live.isEmpty ? "on" : on ? "off" : "none")
                j["detail"] = J(!live.isEmpty ? "live (\(live.count), since \(fmtTime(live.map { $0["since"].dbl }.min(), "HH:mm")))"
                                : on ? "configured, not running" : installed ? "deactivated" : "not installed")
                j["path"] = c["path"]; j["key"] = c["key"]; j["match"] = c["match"]
                if let t = template(c["id"].s) {            // what this studio version assumes about the app, and whether the owner changed it
                    j["defaults"] = ["path": J(t.path), "key": J(t.key), "match": J(t.match)]
                    j["edited"] = .bool((t.path, t.key, t.match) != (c["path"].s, c["key"].s, c["match"].s))
                }
                if !on, let other = otherServersKey(c, home: home) {
                    j["hint"] = J("Its config file lists servers under `\(other)`, not `\(c["key"].s)`: the app may have changed its format. Press ⚙ and set Servers key to \(other).")
                }
                return on ? seen(j, c, entry, used: live.map { $0["since"].dbl }.max() ?? 0) : j
            }
            let active = c["active"].optBool ?? true
            j["active"] = .bool(active)
            j["target"] = J(target(c)); j["secrets"] = J(secretNames(c))
            if let a = serverAssumptions[c["id"].s] { j["assumes"] = J(a) }
            if !active { j["state"] = "none"; j["detail"] = "deactivated"; return j }
            switch c["id"].s {
            case "github":
                let g = github ?? GitHubBridge.probe()
                j["state"] = J(g)
                j["detail"] = J(GitHubBridge.isLive ? "github-mcp-server live" : g == "on" ? "ready (gh token), starts on first use"
                                : g == "off" ? "installed · run gh auth login" : "brew install github-mcp-server")
            case "xcode-tools":
                j["state"] = J(XcodeBridge.isLive ? "on" : "off")
                j["detail"] = J(XcodeBridge.isLive ? "Xcode mcpbridge live" : "Xcode mcpbridge, starts on first use")
            case "vscode-tools":
                let r = VSCodeBridge.report(home: home), n = r["windows"].arr.count
                j["state"] = J(n > 0 ? "on" : r["installed"].s.isEmpty ? "none" : "off")
                j["detail"] = J(r["installed"].s.isEmpty ? r["head"].s : r["head"].s + (n > 0 ? "" : " · open a VS Code window"))
                j["extension"] = r
            default:
                let found = !c["url"].s.isEmpty || Sh.which(c["command"].s) != nil
                j["state"] = J(found ? "on" : "none")
                j["detail"] = J(found ? "agents use it · \(target(c))" : "\(c["command"].s) not found on PATH")
                if !found { j["trouble"] = ["say": J("\(c["command"].s) was not found on this Mac."), "fix": "configure"] }
                let gone = missing(c)
                if !gone.isEmpty { j["trouble"] = ["say": J("\(gone.joined(separator: ", ")) is not in the Keychain, so agents run without this server. Enter it again."), "fix": "configure"] }
            }
            let open = ["xcode-tools", "vscode-tools"].contains(c["id"].s) && j["state"].s == "on"       // Xcode or a window answers now; GitHub's "on" is only a sign-in
            return seen(j, c, nil, used: open ? now() : 0)
        }
    }
}

extension JSON {
    /// The value when it is a JSON bool, else nil.
    var optBool: Bool? { if case .bool(let b) = self { return b }; return nil }
}
