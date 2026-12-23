@_spi(Internal) import SwilChainCore
import Foundation

/// Every Home connection in one registry: built-in ones (studio defaults) and ones the owner adds.
/// - client: an app that uses the studio. Active = its MCP config holds a `game-studio` entry (so `studio connect` stays in step).
/// - server: an MCP server the studio's agents use. Active = flag; built-in `github` and `xcode-tools` gate the bridges.
/// Config `connections` stores added records and edits of built-ins (same id wins); `connections_hidden` lists deleted built-ins.
public enum Connections {
    static let builtins: [JSON] = [
        ["id": "vscode", "kind": "client", "name": "VS Code", "path": "~/Library/Application Support/Code/User/mcp.json", "key": "servers",
         "match": "visual studio code|vscode", "builtin": true,
         "ai": "Copilot agent mode, model picked in VS Code", "how": "VS Code starts `studio mcp --role owner` (stdio)"],
        ["id": "claude-desktop", "kind": "client", "name": "Claude desktop", "path": "~/Library/Application Support/Claude/claude_desktop_config.json",
         "key": "mcpServers", "match": "claude-ai|claude desktop", "builtin": true,
         "ai": "Claude, your claude.ai plan", "how": "Claude desktop starts the studio server (stdio)"],
        ["id": "claude-code", "kind": "client", "name": "Claude Code", "path": "~/.claude.json", "key": "mcpServers", "match": "claude-code|claude code", "builtin": true,
         "ai": "Claude, model of that session", "how": "Claude Code starts the studio server (stdio)"],
        ["id": "codex", "kind": "client", "name": "Codex", "path": "~/.codex/config.toml", "key": "toml", "match": "codex", "builtin": true,
         "ai": "GPT via Codex, your ChatGPT plan", "how": "Codex starts the studio server (stdio)"],
        ["id": "xcode", "kind": "client", "name": "Xcode agents", "path": "~/Library/Developer/Xcode/CodingAssistant/mcp-servers.json",
         "key": "mcpServers", "match": "xcode", "builtin": true,
         "ai": "Xcode agent: Claude or ChatGPT", "how": "Xcode starts the studio server (stdio)", "pair": "xcode-tools"],
        ["id": "github", "kind": "server", "name": "GitHub", "builtin": true, "active": true,
         "how": "Studio starts github-mcp-server (stdio, your gh token) on first use", "users": "studio + agents"],
        ["id": "xcode-tools", "kind": "server", "name": "Xcode tools", "builtin": true, "active": true, "pair": "xcode",
         "how": "Studio starts xcrun mcpbridge (stdio) on first use", "users": "studio + agents"],
        ["id": "vscode-tools", "kind": "server", "name": "VS Code tools", "builtin": true, "active": true, "pair": "vscode",
         "how": "Game Studio MCP extension serves each VS Code window (studio vscode-ext)", "users": "studio + agents"],
    ]

    /// Apps that can be added (presets); deleted built-in clients come back through this list too.
    public static let presets: [(id: String, name: String, path: String, key: String, match: String)] = [
        ("cursor", "Cursor", "~/.cursor/mcp.json", "mcpServers", "cursor"),
        ("windsurf", "Windsurf", "~/.codeium/windsurf/mcp_config.json", "mcpServers", "windsurf"),
        ("zed", "Zed", "~/.config/zed/settings.json", "context_servers", "zed"),
        ("gemini", "Gemini CLI", "~/.gemini/settings.json", "mcpServers", "gemini"),
        ("lmstudio", "LM Studio", "~/.lmstudio/mcp.json", "mcpServers", "lm studio"),
    ]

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

    static func slug(_ s: String) -> String {
        String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }).split(separator: "-").joined(separator: "-")
    }

    static func expand(_ p: String, _ home: String) -> String { p.hasPrefix("~/") ? Files.join(home, String(p.dropFirst(2))) : p }

    /// Write (or remove) the studio entry in a client app's MCP config.
    static func writeClient(_ c: JSON, remove: Bool, studio: String, home: String) throws -> String {
        let p = expand(c["path"].s, home)
        if c["key"].s == "toml" { return try OwnerMCP.codexToml(p, remove, studio) }
        return try OwnerMCP.jsonServers(p, remove, studio, label: c["name"].s, key: c["key"].s)
    }

    /// Does the client's config hold the studio entry right now?
    public static func configured(_ c: JSON, home: String = NSHomeDirectory()) -> Bool {
        let p = expand(c["path"].s, home)
        if c["key"].s == "toml" { return (Files.read(p) ?? "").contains("[mcp_servers.game-studio]") }
        return JSON.parse(Files.read(p) ?? "")?[c["key"].s].obj["game-studio"] != nil
    }

    public static func isActive(_ id: String, home: String = NSHomeDirectory()) -> Bool {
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
                                 studio: String = Config.studioBin(), home: String = NSHomeDirectory()) -> String {
        var c: JSON
        if let b = builtins.first(where: { $0["id"].s == preset }) { c = b }
        else if let p = presets.first(where: { $0.id == preset }) {
            c = ["kind": "client", "id": J(p.id), "name": J(p.name), "path": J(p.path), "key": J(p.key), "match": J(p.match),
                 "ai": J("model chosen in \(p.name)"), "how": J("\(p.name) starts the studio server (stdio)")]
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

    /// Add an MCP server for the studio's agents: a command line (stdio) or an http(s) URL.
    public static func addServer(name: String, target: String, env: [String: String] = [:], id: String? = nil) -> String {
        let n = id ?? slug(name), t = target.trimmed
        guard !n.isEmpty, !t.isEmpty else { return "FAIL give the server a name and a command or URL" }
        guard !["studio", "game-studio"].contains(n), id != nil || get(n)?["builtin"].truthy != true else { return "FAIL \(n) is reserved" }
        var s: JSON = ["kind": "server", "id": J(n), "name": J(name.trimmed), "env": J(env), "active": .bool(get(n)?["active"].optBool ?? true)]
        if t.hasPrefix("http://") || t.hasPrefix("https://") { s["url"] = J(t) }
        else { let parts = t.split(separator: " ").map(String.init); s["command"] = J(parts[0]); s["args"] = J(Array(parts.dropFirst())) }
        return store(s, ": agents get its tools from their next run")
    }

    /// Deactivate or reactivate without deleting: a client loses/regains its config entry, a server is skipped/used.
    public static func setActive(_ id: String, _ on: Bool, studio: String = Config.studioBin(), home: String = NSHomeDirectory()) -> String {
        guard var c = get(id) else { return "FAIL unknown connection \(id)" }
        if c["kind"].s == "client" {
            do { return try writeClient(c, remove: !on, studio: studio, home: home) } catch { return "FAIL \(c["name"].s): \(error)" }
        }
        c["active"] = .bool(on)
        return store(c, on ? " activated" : " deactivated")
    }

    /// Change a connection's settings. Client: name, path, key, match (moves the entry when active). Server: name, target.
    public static func update(_ id: String, _ f: [String: String], studio: String = Config.studioBin(), home: String = NSHomeDirectory()) -> String {
        guard let old = get(id) else { return "FAIL unknown connection \(id)" }
        if old["kind"].s == "server" {
            if old["builtin"].truthy { return "FAIL \(old["name"].s) is built in: it can be deactivated, not reconfigured" }
            return addServer(name: f["name"] ?? old["name"].s, target: f["target"] ?? target(old), env: old["env"].obj.mapValues { $0.s }, id: id)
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
    public static func delete(_ id: String, studio: String = Config.studioBin(), home: String = NSHomeDirectory()) -> String {
        guard let c = get(id) else { return "FAIL unknown connection \(id)" }
        do {
            if c["kind"].s == "client" { _ = try writeClient(c, remove: true, studio: studio, home: home) }    // forgotten here, it would still start the studio
            try save(saved().filter { $0["id"].s != id })
            if c["builtin"].truthy { try Config.set("connections_hidden", J(hidden().union([id]).sorted())) }
            return "OK \(c["name"].s) deleted"
        } catch { return "FAIL \(c["name"].s): \(error)" }
    }

    /// Command line or URL of a server record.
    public static func target(_ c: JSON) -> String { c["url"].s.isEmpty ? ([c["command"].s] + c["args"].strings).joined(separator: " ") : c["url"].s }

    /// Added, active MCP servers for agent runs.
    public static func servers() -> [JSON] {
        all().filter { $0["kind"].s == "server" && !$0["builtin"].truthy && $0["active"].optBool != false }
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
    static func links(_ sessions: [JSON], home: String, github: String?) -> [JSON] {
        all().map { c in
            var j: JSON = ["id": c["id"], "name": c["name"], "kind": c["kind"], "builtin": .bool(c["builtin"].truthy), "pair": c["pair"],
                           "ai": c["ai"], "how": J(c["how"].str ?? (c["url"].s.isEmpty ? "each agent CLI starts it (stdio)" : "agents call it over HTTP")),
                           "users": J(c["users"].str ?? "agents")]
            if c["kind"].s == "client" {
                let keys = c["match"].s.split(separator: "|").map(String.init)
                let live = sessions.filter { s in keys.contains { s["client"].s.lowercased().contains($0) } }
                let on = configured(c, home: home), installed = FileManager.default.fileExists(atPath: (expand(c["path"].s, home) as NSString).deletingLastPathComponent)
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
                return j
            }
            let active = c["active"].optBool ?? true
            j["active"] = .bool(active)
            j["target"] = J(target(c))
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
            }
            return j
        }
    }
}

extension JSON {
    /// The value when it is a JSON bool, else nil.
    var optBool: Bool? { if case .bool(let b) = self { return b }; return nil }
}
