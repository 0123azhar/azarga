// Providers: the studio's side of the agent backends. The Claude, Codex, Gemini, retry and simulated adapters live in
// SwilChainBackends; this file chooses and builds them, and StudioBackendHost gives them the studio's config, quota and test hooks.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
import Foundation

public enum Providers {
    public static let catalog = ["claude", "codex", "gemini"]
    public static let adapters = ["claude", "codex", "gemini"]
    /// Which of them runs the provider `name`; a provider of the owner names one.
    /// Which command line a provider is, or works like.
    public static func adapter(_ name: String) -> String { Config.get("providers.\(name).adapter").str ?? name }
    public static func allNames() -> [String] {
        Array(Set(catalog + Config.get("providers").obj.keys)).filter { !Config.get("providers.\($0).deleted").truthy }.sorted()
    }

    /// How an agent CLI launches the studio MCP server for one role.
    static func mcpCommand(_ role: String, _ project: String, _ workId: Int?, _ actor: String) -> (command: String, args: [String], env: [String: String]) {
        var args = role == "owner" ? ["mcp", "--role", "owner"] : ["mcp", "--role", role, "--project", project]
        if let w = workId { args += ["--work", String(w)] }
        var e = ["GAME_STUDIO_HOME": Config.gsHome(), "STUDIO_ACTOR": actor]
        let t = Config.toolkit()
        if !t.isEmpty { e["GAME_STUDIO_TOOLKIT"] = t }
        return (Config.studioBin(), args, e)
    }

    static func childEnv() -> [String: String] { CLIStream.childEnv(paidAPIAuthorized: Config.get("paid_api.authorized").truthy) }

    static func cancelled(_ workId: Int?) throws -> Bool {
        guard let w = workId else { return false }
        return try DB.one("SELECT state FROM work WHERE id=?", w)?["state"].s == "cancelled"
    }

    /// Run a CLI, feed lines to onLine, enforce the timeout and honour cancellation. Returns (code, why, stderr tail).
    static func stream(_ args: [String], stdin: String, cwd: String, timeoutS: Double, workId: Int?,
                       onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String) {
        let secrets = try Connections.environment(args), paid = try Accounts.prepare(Accounts.running, args, childEnv())
        return try CLIStream.run(paid.args, stdin: stdin, cwd: cwd, timeoutS: timeoutS, env: paid.env.merging(secrets) { mine, _ in mine },
                          activity: workId.map { w in { Activity.append(w, $0) } }, isCancelled: { try cancelled(workId) }, onLine: onLine)
    }

    /// Test hook: replaces the process runner (args, stdin, cwd, timeout, work id, line handler).
    static var streamer: ([String], String, String, Double, Int?, (String) throws -> Void) throws -> (code: Int32, why: String, err: String) = {
        try stream($0, stdin: $1, cwd: $2, timeoutS: $3, workId: $4, onLine: $5)
    }

    /// Test hook for the provider-owned, zero-token login checks used during onboarding.
    static var authChecker: (String, String) -> JSON = { name, bin in
        switch name {
        case "claude":
            let r = Sh.run([bin, "auth", "status", "--json"], timeout: 15)
            let j = JSON.parse(r.out)
            let ok = r.ok && j?["loggedIn"].truthy == true
            return ["authenticated": J(ok), "message": J(ok ? "Signed in to Claude." : "Claude is not signed in. Complete `claude auth login` first.")]
        case "codex":
            let r = Sh.run([bin, "login", "status"], timeout: 15)
            let ok = r.ok && Rx("logged in", ci: true).test(r.text)
            return ["authenticated": J(ok), "message": J(ok ? "Signed in to ChatGPT / Codex." : "Codex is not signed in. Complete `codex login` first.")]
        default:
            // Gemini has no command that tells: it is taken as signed in, and `checked` says that nobody looked.
            return ["authenticated": true, "checked": false, "message": "Gemini has no command that says whether it is signed in."]
        }
    }

    public static func names() -> [String] {
        Config.get("providers").obj.filter { $0.value["enabled"].optBool != false && barred($0.key) == nil }.keys.sorted()
    }

    /// Why this agent may not run here, by `security.providers` and `security.sign_in`, which an organisation can fix (Managed). A simulated one uses nobody's service.
    public static func barred(_ name: String) -> String? {
        guard !Config.get("providers.\(name).sim").truthy else { return nil }
        let allowed = Config.get("security.providers").strings, who = Managed.holds("security") ? "Your organisation allows" : "The security settings allow"
        if !allowed.isEmpty, !allowed.contains(name) { return "\(who) only these agents on this Mac: \(allowed.joined(separator: ", "))." }
        switch (Config.get("security.sign_in").s, Accounts.mode(name)) {
        case ("key", .plan): return "\(who) agents only on an API key, so \(name) needs one."
        case ("plan", .key): return "\(who) agents only on a subscription, so \(name) cannot run on an API key."
        default: return nil
        }
    }

    /// Local-only readiness for onboarding. Provider credentials remain owned by the desktop app/CLI.
    public static func localStatus(_ name: String) -> JSON {
        let bin = Config.findBin(name)
        let adapter = adapter(name)
        let app = adapter == "codex" ? "/Applications/ChatGPT.app" : adapter == "gemini" ? "/Applications/Gemini.app" : "/Applications/Claude.app"
        return ["provider": J(name), "available": J(!bin.isEmpty), "binary": J(bin),
                "desktop_app": J(Files.isDir(app)), "auth": "desktop-or-cli-session",
                "message": J(bin.isEmpty
                    ? "Install and sign in to the provider desktop app or CLI first; Studio never stores its password or token."
                    : "Local CLI found. Authentication stays in the provider app/CLI; Studio passes its tools over MCP per run.")]
    }

    /// Provider-owned, zero-token login check. It launches a subprocess and must not run from a SwiftUI body.
    public static func authenticationStatus(_ name: String) -> JSON {
        if Accounts.mode(name) == .key {
            let there = Secrets.read(name) != nil
            return ["authenticated": .bool(there), "message": J(there ? "Runs on your API key." : "Its API key is not in the Keychain.")]
        }
        let status = localStatus(name)
        guard status["available"].truthy else { return ["authenticated": false, "message": status["message"]] }
        let adapter = adapter(name)
        return authChecker(adapter, status["binary"].s)
    }

    /// Clear the locally owned CLI session. Studio never reads or handles its credentials.
    package static var logoutRunner: ([String]) -> ShResult = { Sh.run($0, timeout: 30) }
    public static func signOut(_ name: String) throws {
        let status = localStatus(name)
        guard status["available"].truthy else { throw StudioError.value(status["message"].s) }
        let adapter = adapter(name)
        let command: [String]
        switch adapter {
        case "claude": command = [status["binary"].s, "auth", "logout"]
        case "codex": command = [status["binary"].s, "logout"]
        default: throw StudioError.value("\(name) must be signed out from its own CLI; this adapter has no non-interactive sign-out command")
        }
        let result = logoutRunner(command)
        guard result.ok else { throw StudioError.value("sign-out failed: \(result.text.cut(240))") }
    }

    /// Provider built-in capabilities (read, write, web) a run keeps. Role agents develop with Studio's own file, terminal and web
    /// tools (AgentTools.swift), so built-ins are off unless the owner lists them in `agent_tools.provider_tools` or the role lacks
    /// the Studio tool that replaces them. The Studio agent (owner role) and runs without MCP are unchanged.
    public static func native(_ spec: RunSpec) -> Set<String> {
        let caps = Set(spec.tools)
        guard let role = spec.mcpRole, MCPServer.baseRole(role) != nil else { return caps }
        let allowed = MCPServer.allowedTools(for: role)
        var keep = Set(Config.get("agent_tools.provider_tools").strings)
        if !allowed.contains("file_read") { keep.insert("read") }
        if !allowed.contains("file_edit"), !allowed.contains("file_write") { keep.insert("write") }
        if !allowed.contains("web_search") { keep.insert("web") }
        return caps.intersection(keep)
    }

    /// Whether the provider's agent is kept inside its work folder: Claude runs with file tools only (no shell, edits outside the
    /// folder are refused), Codex in its OS sandbox (`workspace-write`). Gemini runs `--approval-mode yolo` with a free shell.
    public static func confined(_ name: String) -> Bool { adapter(name) != "gemini" }

    public static func get(_ name: String) throws -> Provider {
        guard names().contains(name) else { throw StudioError.value("provider \(name) is not onboarded") }
        if Config.get("providers.\(name).sim").truthy { return Retrying(Sim(name: name)) }
        switch adapter(name) {
        case "claude": return Retrying(Metered(inner: Claude(name: name)))
        case "codex": return Retrying(Metered(inner: Codex(name: name)))
        case "gemini": return Retrying(Metered(inner: Gemini(name: name)))
        default: throw StudioError.value("unknown provider \(name)")
        }
    }

    static func transient(_ r: RunResult) -> Bool { Backends.transient(r) }

    /// Test hook: how retry waits are slept (seconds).
    static var retrySleep: (Double) -> Void = { usleep(useconds_t(min($0, 600) * 1_000_000)) }
    /// Test hook: what a simulated agent is asked.
    static var simAsked: ((RunSpec) -> Void)?
}

extension Providers {

    /// Smallest value that satisfies a strict JSON schema (used by the simulated provider).
    static func simFill(_ schema: JSON) -> JSON { SimBackend.fill(schema) }

    /// The studio's part of a simulated QA run: when the script gives no acceptance checks, pass every criterion in the prompt.
    static func simShape(_ spec: RunSpec, _ data: inout JSON) {
        if Demo.here { return DemoScript.answer(spec, &data) }
        guard spec.node == "qa", data["acceptance_checks"].arr.isEmpty,
              let block = spec.prompt.components(separatedBy: "ACCEPTANCE CRITERIA (verified by the orchestrator):\n").dropFirst().first else { return }
        let criteria = block.lines.prefix { $0.hasPrefix("- ") }.map { Proof.split(String($0.dropFirst(2))).1 }
        data["acceptance_checks"] = .array(criteria.map { ["criterion": J($0), "method": "automated", "passed": true, "evidence": "simulated fresh check"] })
    }
}

// The SwilChainBackends adapters under their studio names, built on the studio host (Wiring.backendHost).
public typealias Claude = ClaudeCodeBackend
public typealias Codex = CodexBackend
public typealias Gemini = GeminiBackend
public typealias Retrying = RetryingBackend
public typealias Sim = SimBackend

extension ClaudeCodeBackend { public init(name: String = "claude") { self.init(name: name, host: StudioBackendHost(name)) } }
extension CodexBackend { public init(name: String = "codex") { self.init(name: name, host: StudioBackendHost(name)) } }
extension GeminiBackend { public init(name: String = "gemini") { self.init(name: name, host: StudioBackendHost(name)) } }
extension RetryingBackend { init(_ inner: Provider) { self.init(inner, host: Wiring.backendHost) } }
extension SimBackend {
    public init(name: String) { self.init(name: name, host: Wiring.backendHost, store: Wiring.store, shape: { Providers.simAsked?($0); Providers.simShape($0, &$1) }) }
}

/// What the backends read from the studio: Config, Connections, the work table, the activity log, Quota and the `Providers` test hooks.
final class StudioBackendHost: BackendHost, RunObserver {
    /// The provider whose runs this one starts, so that they are paid as the owner chose for it; "" for none in particular.
    let provider: String
    init(_ provider: String = "") { self.provider = provider }

    func binary(_ backend: String) -> String { Config.findBin(backend) }

    func settings(_ backend: String) -> BackendSettings {
        let r = Config.get("call_retry")
        return BackendSettings(models: Config.get("providers.\(backend).models").obj.mapValues(\.s),
                               efforts: Config.get("effort").obj.mapValues(\.s),
                               featuresOff: Config.get("codex_features_off").strings,
                               retry: (r["attempts"].optInt ?? 2, r["base_s"].optDbl ?? 5, r["max_s"].optDbl ?? 60),
                               pool: Config.get("providers.\(backend).pool").str ?? backend)
    }

    func nativeTools(_ spec: RunSpec) -> Set<String> { Providers.native(spec) }

    func mcpCommand(role: String, project: String, run: Int?, actor: String) -> MCPLaunch {
        let m = Providers.mcpCommand(role, project, run, actor)
        return MCPLaunch(command: m.command, args: m.args, env: m.env)
    }

    func extraMCPServers() -> [JSON] { Connections.servers() }
    func isCancelled(_ run: Int?) throws -> Bool { try Providers.cancelled(run) }
    func activity(_ run: Int, _ line: String) { Activity.append(run, line) }
    var observer: RunObserver { self }

    func stream(_ args: [String], stdin: String, cwd: String, timeoutS: Double, run: Int?,
                onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String) {
        try Accounts.$running.withValue(provider) { try Providers.streamer(args, stdin, cwd, timeoutS, run, onLine) }
    }

    func sleep(_ seconds: Double) { Providers.retrySleep(seconds) }

    func rateLimit(_ backend: String, _ info: JSON) throws -> Bool { try Quota.ingestClaude(info) }
    func throttled(_ backend: String, resetsAt: Double?, _ why: String) throws { try Quota.markThrottled(backend, resetsAt, why) }
    func afterRun(_ backend: String) throws -> JSON? { Quota.codexAfterRun() }

    func simulatedPool(_ pool: String, backend: String) {
        Quota.addPool(pool, ["provider": J(backend), "billing": "subscription", "auto": true, "members": "simulated", "check": "simulated"])
    }

    func simulatedReading(_ pool: String, usedPct: Double, resetsAt: Double, note: String) throws {
        try Quota.record(pool, "five_hour", usedPct, resetsAt, "provider-reported", note)
    }
}
