// VS Code's language features inside the studio's MCP servers, as `vscode_<tool>`. VS Code has no MCP server of its own, so the
// studio ships one: the extension in studio/vscode-mcp (`studio vscode-ext` installs it). Each VS Code window serves its tools on a
// private Unix socket and lists its workspace folders in $GAME_STUDIO_HOME/vscode/<pid>.json; the studio talks to it via `nc -U`.
// The studio picks the window holding the app's folder (worktree first, then repo); relative paths resolve against that folder and
// absolute ones must stay inside it. Read-only for agents (diagnostics, symbols, definitions, references, hover, open editors);
// the owner may also open a file in VS Code.
// The studio also looks after the extension itself: `report` (installed and shipped version, each window's version and whether it
// answers), `monitor` (scheduler hook: tidies closed windows, updates an outdated extension, tells the owner once about anything
// they must do) and `manage` (status, install/update, remove, reload windows) behind `studio vscode-ext` and the owner tool
// `vscode_extension`. None of this calls an agent.
@_spi(Internal) import SwilChainCore
import Foundation

public enum VSCodeBridge {
    public static let roleTools: [String: [String]] = {
        let nav = ["document_symbols", "workspace_symbols", "find_definition", "find_references", "hover"]
        let code = ["get_diagnostics"] + nav + ["open_editors"]
        return ["research": nav, "planning": nav, "engineer": code, "qa": code, "release": ["get_diagnostics"], "owner": code + ["open_file"]]
    }()
    static let pathKeys = ["path"]

    /// Test hook: answer one JSON-RPC request for every window instead of a real socket.
    public static var transport: (@Sendable (JSON) throws -> JSON)? {
        didSet { lock.lock(); clients = [:]; lock.unlock() }
    }
    private static var clients: [String: StdioMCP] = [:]
    private static let lock = NSLock()

    static func dir() -> String { Files.join(Config.gsHome(), "vscode") }

    /// Live VS Code windows running the extension: pid, socket, folders.
    public static func windows() -> [JSON] {
        let d = dir()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { n in
            guard let s = try? String(contentsOfFile: Files.join(d, n), encoding: .utf8), let j = JSON.parse(s) else { return nil }
            guard transport != nil || (kill(pid_t(j["pid"].int), 0) == 0 && Files.exists(j["socket"].s)) else { return nil }
            return j
        }
    }

    static func client(_ socket: String) -> StdioMCP {
        lock.lock(); defer { lock.unlock() }
        if let c = clients[socket] { return c }
        let c = StdioMCP("VS Code", client: "game-studio") { ("/usr/bin/nc", ["-U", socket], nil) }
        c.transport = transport
        clients[socket] = c
        return c
    }

    public static var isLive: Bool { !windows().isEmpty }

    /// "on" (a window is serving), "off" (extension installed, no window), "none" (not installed or deactivated on Home).
    public static func status() -> String {
        if !Connections.isActive("vscode-tools") { return "none" }
        if isLive { return "on" }
        return installed() ? "off" : "none"
    }

    // ---------------------------------------------------------------- extension install

    static var codeCLI: String? {
        Sh.which("code") ?? ["/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code", "/usr/local/bin/code"].first { Files.executable($0) }
    }
    static func installed(home: String = VSCodeBridge.home) -> Bool { installedVersion(home: home) != nil }

    /// Test hooks: stand in for the `code` command (and skip the vsix build); the version the studio ships.
    package static var codeRunner: (([String]) -> ShResult)?
    public static var bundledOverride: String?

    /// Home folder holding `.vscode/extensions` (tests point it at a scratch folder).
    public static var home = NSHomeDirectory()
    static let extPrefix = "game-studio.studio-mcp-"
    static func source() -> String { Files.resolve(Files.join(Config.toolkit(), "../../studio/vscode-mcp")) }

    /// Version of the extension the studio ships (studio/vscode-mcp/package.json); "" when the source is not there.
    public static func bundledVersion() -> String {
        bundledOverride ?? Files.read(Files.join(source(), "package.json")).flatMap(JSON.parse)?["version"].str ?? ""
    }

    /// Newest installed version, nil when not installed. Folders VS Code has marked for removal (`.obsolete`) do not count.
    public static func installedVersion(home: String = VSCodeBridge.home) -> String? {
        let d = Files.join(home, ".vscode/extensions")
        let gone = Files.read(Files.join(d, ".obsolete")).flatMap(JSON.parse)?.obj.filter { $0.value.truthy }.map { $0.key } ?? []
        return Files.ls(d).filter { $0.hasPrefix(extPrefix) && !gone.contains($0) }.map { String($0.dropFirst(extPrefix.count)) }
            .max { older($0, $1) }
    }

    /// Dotted version compare: is `a` older than `b`.
    static func older(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r }
        }
        return false
    }

    /// Build studio/vscode-mcp into a .vsix and install it with VS Code's `code` CLI (or uninstall it).
    public static func install(remove: Bool) throws -> String {
        if let fake = codeRunner {
            let r = fake(remove ? ["--uninstall-extension", "game-studio.studio-mcp"] : ["--install-extension", "studio-mcp.vsix", "--force"])
            guard r.code == 0 else { throw StudioError.value(r.text.cut(300)) }
            return remove ? "uninstalled; reload VS Code windows" : "installed studio-mcp.vsix; reload VS Code windows (Developer: Reload Window)"
        }
        guard let code = codeCLI else { throw StudioError.value("VS Code's `code` command not found (install VS Code, or Shell Command: Install 'code' command in PATH)") }
        if remove {
            let r = Sh.run([code, "--uninstall-extension", "game-studio.studio-mcp"], timeout: 120)
            guard r.code == 0 else { throw StudioError.value((r.out + r.err).cut(300)) }
            return "uninstalled; reload VS Code windows"
        }
        let b = Sh.run(["python3", Files.join(source(), "build_vsix.py"), NSTemporaryDirectory()], timeout: 60)
        guard b.code == 0, let line = b.out.split(separator: "\n").last(where: { $0.hasPrefix("OK: ") }) else { throw StudioError.value("vsix build failed: " + (b.out + b.err).cut(300)) }
        let vsix = String(line.dropFirst(4))
        let r = Sh.run([code, "--install-extension", vsix, "--force"], timeout: 180)
        guard r.code == 0, !(r.out + r.err).contains("Failed Installing") else { throw StudioError.value((r.out + r.err).cut(300)) }
        return "installed \((vsix as NSString).lastPathComponent); reload VS Code windows (Developer: Reload Window)"
    }

    // ---------------------------------------------------------------- report, monitor, manage

    /// Everything about the extension in one record, from files only (plus one ping per window when asked):
    /// active, vscode (the `code` command exists), installed, bundled, state (ok | outdated | missing | no-vscode | deactivated),
    /// windows [pid, folders, version, responding, reload], issues (what the owner must do), head (one line).
    public static func report(ping: Bool = false, home: String = VSCodeBridge.home) -> JSON {
        let active = Connections.isActive("vscode-tools"), inst = installedVersion(home: home) ?? "", bundled = bundledVersion()
        let hasCode = codeRunner != nil || codeCLI != nil
        let state = !active ? "deactivated" : inst.isEmpty ? (hasCode ? "missing" : "no-vscode") : !bundled.isEmpty && older(inst, bundled) ? "outdated" : "ok"
        var issues: [String] = []
        let wins: [JSON] = windows().map { w in
            let v = w["version"].str ?? "0.1.0"                  // 0.1.0 did not report its version
            var ok = true
            if ping { ok = (try? client(w["socket"].s).request("ping", timeout: 5)) != nil }
            if !ok { issues.append("VS Code window \(w["pid"].int) does not answer: reload it (Developer: Reload Window)") }
            return ["pid": w["pid"], "folders": w["folders"], "version": J(v), "responding": .bool(ok), "reload": .bool(!inst.isEmpty && older(v, inst))]
        }
        let stale = wins.filter { $0["reload"].truthy }.count
        if stale > 0 { issues.append("\(stale) VS Code window\(stale == 1 ? " still runs" : "s still run") the old extension: reload (`studio vscode-ext reload`)") }
        if state == "outdated", let e = (try? DB.kvGet("vscode_ext_error"))?.str, !e.isEmpty { issues.append("update to \(bundled) failed: \(e)") }
        let head: String
        switch state {
        case "deactivated": head = "VS Code tools are deactivated"
        case "no-vscode": head = "VS Code not found"
        case "missing": head = "extension not installed (`studio vscode-ext install`)"
        default: head = "extension \(inst)" + (state == "outdated" ? ", \(bundled) available" : ", up to date")
            + " · \(wins.count) window\(wins.count == 1 ? "" : "s") serving" + (stale > 0 ? ", \(stale) to reload" : "")
        }
        return ["active": .bool(active), "vscode": .bool(hasCode), "installed": J(inst), "bundled": J(bundled), "state": J(state),
                "windows": .array(wins), "issues": J(issues), "head": J(head)]
    }

    /// Report as lines for the CLI and the owner tool.
    static func lines(_ r: JSON) -> [String] {
        r["windows"].arr.map { w in
            "window \(w["pid"].int) v\(w["version"].s)\(w["responding"].truthy ? "" : " NOT ANSWERING")\(w["reload"].truthy ? " (needs reload)" : ""): "
                + w["folders"].strings.joined(separator: ", ")
        } + r["issues"].strings.map { "! " + $0 }
    }

    /// Remove the files of windows that have closed without cleaning up.
    static func prune() {
        guard transport == nil else { return }
        let d = dir()
        for n in Files.ls(d) where n.hasSuffix(".json") {
            guard let pid = Int(n.dropLast(5)), kill(pid_t(pid), 0) != 0 else { continue }
            for f in [n, "\(pid).sock"] { try? FileManager.default.removeItem(atPath: Files.join(d, f)) }
        }
    }

    private static var lastCheck = 0.0

    /// Scheduler hook, no agent calls. Every `vscode.check_s` seconds: tidy closed windows, update an outdated extension once per
    /// shipped version (`vscode.auto_update`), and tell the owner once when something new needs them (a failed update, windows
    /// to reload, a window that does not answer). The last report is kept in kv `vscode_ext`.
    @discardableResult
    public static func monitor(force: Bool = false, home: String = VSCodeBridge.home) -> JSON {
        lock.lock()
        let due = force || now() - lastCheck >= max(30, Config.get("vscode.check_s").dbl)
        if due { lastCheck = now() }
        lock.unlock()
        guard due else { return .null }
        prune()
        var r = report(ping: true, home: home), updated = ""
        guard r["active"].truthy else { return r }
        let bundled = r["bundled"].s
        if r["state"].s == "outdated", Config.get("vscode.auto_update").optBool ?? true, (try? DB.kvGet("vscode_ext_tried"))?.str != bundled {
            try? DB.kvSet("vscode_ext_tried", J(bundled))        // one attempt per version; `studio vscode-ext install` retries by hand
            do {
                _ = try install(remove: false)
                try? DB.kvSet("vscode_ext_error", .null)
                updated = "updated from \(r["installed"].s) to \(bundled)"
                _ = try? DB.audit("vscode_ext.updated", ["from": r["installed"], "to": J(bundled)])
            } catch { try? DB.kvSet("vscode_ext_error", J("\(error)".cut(200))) }
            r = report(ping: false, home: home)
        }
        let issues = r["issues"].strings, sig = issues.joined(separator: "|")
        if sig != ((try? DB.kvGet("vscode_ext_issues"))?.str ?? "") || !updated.isEmpty {
            try? DB.kvSet("vscode_ext_issues", J(sig))
            if !issues.isEmpty || !updated.isEmpty {
                _ = try? Notify.send(nil, "VS Code extension", ([updated] + issues).filter { !$0.isEmpty }.joined(separator: "\n"))
            }
        }
        try? DB.kvSet("vscode_ext", r)
        return r
    }

    /// Owner actions: status | install (also updates) | remove | reload (windows on an old version, or one window by pid).
    public static func manage(_ action: String, window: Int? = nil, home: String = VSCodeBridge.home) throws -> (String, [String]) {
        var did = ""
        switch action {
        case "", "status": break
        case "install", "update":
            did = try install(remove: false)
            try? DB.kvSet("vscode_ext_error", .null)
            if !Connections.isActive("vscode-tools") { _ = Connections.setActive("vscode-tools", true) }
        case "remove", "uninstall": did = try install(remove: true)
        case "reload":
            let want = report(home: home)["windows"].arr.filter { window == nil ? $0["reload"].truthy : $0["pid"].int == window }
            if want.isEmpty { return (window == nil ? "no VS Code window needs a reload" : "no VS Code window \(window!)", lines(report(home: home))) }
            var out: [String] = []
            for w in want {
                let sock = windows().first { $0["pid"].int == w["pid"].int }?["socket"].s ?? ""
                let (text, err) = (try? client(sock).call("reload_window", [:], timeout: 15)) ?? ("no answer", true)
                out.append("window \(w["pid"].int): " + (err ? "reload it by hand, Developer: Reload Window (\(text.cut(80)))" : "reloading"))
                lock.lock(); clients[sock] = nil; lock.unlock()   // the reloaded window opens a new socket
            }
            _ = try? DB.audit("vscode_ext.reload", actor: "owner", ["windows": J(want.map { $0["pid"].int })])
            return ("reload asked for \(want.count) window\(want.count == 1 ? "" : "s")", out)
        default: throw StudioError.value("unknown action \(action) (status, install, remove, reload)")
        }
        if !did.isEmpty { _ = try? DB.audit("vscode_ext.\(action)", actor: "owner") }
        let r = report(ping: true, home: home)
        return (did.isEmpty ? r["head"].s : "\(did) · \(r["head"].s)", lines(r))
    }

    // ---------------------------------------------------------------- tools for a role

    /// The window and folder for an app: the window whose folders contain (or sit inside) the worktree, else the repo.
    static func window(_ p: JSON) throws -> (JSON, String) {
        let ws = windows()
        for dir in [p["workdir"].s, p["repo"].s] where !dir.isEmpty {
            let root = Files.resolve(dir)
            if let w = ws.first(where: { $0["folders"].strings.map(Files.resolve).contains { f in root == f || root.hasPrefix(f + "/") || f.hasPrefix(root + "/") } }) {
                return (w, root)
            }
        }
        throw StudioError.value("no VS Code window has \(p["slug"].s) open with the Game Studio MCP extension (`studio workspace \(p["slug"].s)`, `studio vscode-ext`)")
    }

    static func tools(role: String, project: JSON?) -> [MCPServer.Tool] {
        guard let allowed = roleTools[role], status() == "on", let w = windows().first, let listed = try? client(w["socket"].s).tools() else { return [] }
        return listed.filter { allowed.contains($0["name"].s) }.map { t in
            let name = t["name"].s
            var schema = t["inputSchema"]
            if project == nil {
                var props = schema["properties"].obj
                props["app"] = ["type": "string", "description": "studio app slug"]
                schema["properties"] = .object(props)
                schema["required"] = J(schema["required"].strings + ["app"])
            }
            return MCPServer.Tool(name: "vscode_\(name)", desc: "VS Code: " + (t["description"].str ?? name).cut(600), params: [], schema: schema) { args in
                try run(name, args, project: project)
            }
        }
    }

    static func run(_ name: String, _ given: JSON, project: JSON?) throws -> String {
        var p = project
        if p == nil {
            guard let slug = given["app"].str, let found = try DB.project(slug) else { throw StudioError.value("give a known app") }
            p = found
        }
        let (w, root) = try window(p!)
        var args = JSON.object(given.obj.filter { $0.key != "app" })
        for k in pathKeys {
            guard let v = args[k].str else { continue }
            if v.split(separator: "/").contains("..") { throw StudioError.value("\(k): '..' is not allowed") }
            let full = v.hasPrefix("/") ? Files.resolve(v) : Files.join(root, v)
            guard full == root || full.hasPrefix(root + "/") else { throw StudioError.value("\(k) must be inside the app's folder") }
            args[k] = J(full)
        }
        let (text, err) = try client(w["socket"].s).call(name, args, timeout: 60)
        return MCPServer.fmt(!err, "vscode \(name)\(err ? ": " + text.cut(200) : "")", err ? nil : J(text))
    }
}
