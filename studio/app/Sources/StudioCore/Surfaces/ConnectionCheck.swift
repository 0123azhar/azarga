// Proves a connection by using it: starts what the app or the agents would start, asks for its tools, and keeps the answer for the page.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMCP
import Foundation

public enum ConnectionCheck {
    /// What the check calls itself. The studio's own server takes it for no app and leaves Xcode and GitHub asleep.
    static let client = "game-studio-check", key = "connection_checks"
    struct Launch { var command = "", args: [String] = [], env: [String: String] = [:], url = "", headers: [String: String] = [:] }

    /// Test hook: starts a server, or calls its URL, and returns the names of its tools.
    static var ask: (_ name: String, Launch) throws -> [String] = { name, l in
        if let url = URL(string: l.url), !l.url.isEmpty {
            let headers = l.headers, c = MCPClient(name, client: client, url: url, headers: { headers })
            return try Blocking.wait { try await c.tools() }.map { $0["name"].s }
        }
        let server = StdioMCP(name, client: client) { (l.command, l.args, l.env) }
        defer { server.close() }                                   // each check left one running, and those kept a new version from being installed
        return try server.tools().map { $0["name"].s }
    }

    /// Test hook: what the app itself says against the entry, where it has a command for that; an organisation's rules show here. nil: nothing.
    static var verdict: (_ id: String) -> String? = { id in
        let bin = Config.findBin(id == "claude-code" ? "claude" : id)
        guard NSClassFromString("XCTestCase") == nil, !bin.isEmpty else { return nil }
        if id == "codex" {
            let r = Sh.run([bin, "mcp", "get", Harness.entryName, "--json"], timeout: 20), j = JSON.parse(r.out)
            if !r.ok { return refusal(r.text, "Codex", "CODEX_HOME") }
            return j?["enabled"] == false ? "Codex does not start it: " + firstNonEmpty(j?["disabled_reason"].s ?? "", "it is switched off there") : nil
        }
        guard id == "claude-code" else { return nil }
        let r = Sh.run([bin, "mcp", "get", Harness.entryName], cwd: NSHomeDirectory(), timeout: 30)
        return r.ok ? nil : refusal(r.text, "Claude Code", "CLAUDE_CONFIG_DIR")
    }
    /// The app's words, or what they mean when it does not see the entry that is in its usual file.
    static func refusal(_ text: String, _ name: String, _ folder: String) -> String? {
        if Rx("no mcp server named", ci: true).test(text) { return "\(name) does not see the entry: it seems to keep its settings in another folder (\(folder)). Choose Configure and give the file there." }
        return text.lines.first { !$0.trimmed.isEmpty }?.trimmed.cut(200)
    }

    /// The last answer for each connection.
    public static func last() -> JSON { (try? DB.kvGet(key)) ?? [:] }

    private static func keep(_ answers: [String: JSON]) { try? DB.kvChange(key) { for (id, a) in answers { $0[id] = a } } }

    /// What an answer was given for: with another command or address it no longer counts.
    static func mark(_ c: JSON, _ launch: Connections.Entry?) -> String {
        sha256Hex(launch.map { ([$0.command] + $0.args).joined(separator: "\n") } ?? Connections.target(c) + (c["secrets"].isNull ? "" : "\n\(c["secrets"].dump()) \(c["secrets_at"].dbl)")).cut(12)
    }

    /// Checks one connection and keeps the answer: ok, say, at, ms, tools (how many), names. It can take half a minute, so never call it from a view.
    @discardableResult
    public static func run(_ id: String, studio: String = Config.studioBin(), home: String = Connections.home) -> JSON {
        guard Connections.get(id) != nil else { return ["ok": false, "say": J("no connection \(id)")] }
        let r = answer(id, studio, home)
        keep([id: r])
        return r
    }

    private static func answer(_ id: String, _ studio: String, _ home: String) -> JSON {
        guard let c = Connections.get(id) else { return .null }
        let entry = c["kind"].s == "client" ? Connections.launch(c, home: home) : nil, began = now()
        var out: JSON = ["at": .double(began), "mark": J(mark(c, entry))]
        do {
            let names = try tools(c, entry, studio, home)
            if c["kind"].s == "client", home == Connections.home || NSClassFromString("XCTestCase") != nil, let no = verdict(id) { throw StudioError.value(no) }
            out["ok"] = true
            out["tools"] = J(names.count)
            out["names"] = J(Array(names.sorted().prefix(200)))
            out["say"] = J("answers with \(names.count) tool\(names.count == 1 ? "" : "s")")
        } catch { out["ok"] = false; out["say"] = J("\(error)".cut(300)) }
        out["ms"] = J(Int((now() - began) * 1000))
        return out
    }

    private static func tools(_ c: JSON, _ entry: Connections.Entry?, _ studio: String, _ home: String) throws -> [String] {
        let id = c["id"].s, name = c["name"].s
        if c["kind"].s == "client" {
            if let t = Connections.trouble(c, home: home, studio: studio) { throw StudioError.value(t.say) }
            guard let e = entry else { throw StudioError.value("\(name) is not connected") }
            // An app that was started from the Finder has no other folders to look for commands in, and none of a terminal's variables.
            let env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "STUDIO_CHECK": "1", "GAME_STUDIO_HOME": Config.gsHome()].merging(e.env) { $1 }
            return try ask(name, Launch(command: e.command, args: e.args, env: env))
        }
        switch id {
        case "github": return try GitHubBridge.shared.tools().map { $0["name"].s }
        case "xcode-tools": return try XcodeBridge.shared.tools().map { $0["name"].s }
        case "vscode-tools":
            let r = VSCodeBridge.report(home: home)
            guard !r["windows"].arr.isEmpty else { throw StudioError.value(r["installed"].s.isEmpty ? r["head"].s : "no VS Code window is open") }
            return VSCodeBridge.tools(role: "owner", project: nil).map(\.name)
        default:
            let secrets = try Connections.values(c)
            // A server may repeat in its error what it was sent, and the answer is kept.
            func asked(_ l: Launch) throws -> [String] {
                do { return try ask(name, l) } catch { throw StudioError.value(secrets.values.reduce("\(error)") { $0.replacingOccurrences(of: $1, with: "•••") }) }
            }
            if !c["url"].s.isEmpty { return try asked(Launch(url: c["url"].s, headers: secrets)) }
            guard let exe = Sh.which(c["command"].s) else { throw StudioError.value("\(c["command"].s) was not found on this Mac") }
            return try asked(Launch(command: exe, args: c["args"].strings, env: c["env"].obj.mapValues(\.s).merging(secrets) { $1 }))
        }
    }

    /// Checks several at once. Xcode asks its owner to allow a new client, so it is left out unless it is live or named; VS Code's tools while no window is open.
    @discardableResult
    public static func runAll(_ ids: [String]? = nil) -> [String: JSON] {
        let asleep = Set((XcodeBridge.isLive ? [] : ["xcode-tools"]) + (VSCodeBridge.report()["windows"].arr.isEmpty ? ["vscode-tools"] : []))
        let want = ids ?? Connections.all().map { $0["id"].s }.filter { !asleep.contains($0) && Connections.isActive($0) }
        var out: [String: JSON] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: want.count) { i in
            let r = answer(want[i], Config.studioBin(), Connections.home)
            lock.withLock { out[want[i]] = r }
        }
        keep(out)
        return out
    }
}
