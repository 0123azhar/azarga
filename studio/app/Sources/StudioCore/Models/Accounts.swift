// How a provider is paid for: the plan its own command line is signed in to, or an API key of the owner. The key stays in the macOS Keychain, only the runs
// of that provider get it, and a monthly limit stops new ones. Anthropic asks products that run its models to use such keys (docs/adr/0008).
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
import Foundation

/// Secrets of the owner in the login Keychain, through Apple's `security`, which reads a new one from its input: an argument could be seen by other programs.
enum Secrets {
    /// Another studio on this Mac, such as a throwaway one, has its own keys and cannot delete the owner's.
    static var service: String {
        let home = Config.gsHome()
        return "game-studio.provider" + (home == Files.join(NSHomeDirectory(), ".game-studio") ? "" : "." + sha256Hex(home).cut(8))
    }
    /// Test hook, and the only store in tests.
    static var memory: [String: String]? = NSClassFromString("XCTestCase") == nil ? nil : [:]
    /// Whether each secret was there, and when that was known. The pages ask every few seconds, and each question starts a program.
    static var seen: [String: (at: Double, there: Bool)] {
        get { lock.withLock { known } }
        set { lock.withLock { known = newValue } }
    }
    private static var known: [String: (at: Double, there: Bool)] = [:]
    private static let lock = NSLock()

    static func read(_ account: String) -> String? {
        let key = memory.map { $0[account] ?? "" } ?? {
            let r = tool(["find-generic-password", "-s", service, "-a", account, "-w"], nil)
            return r.ok ? r.out.trimmed : ""
        }()
        lock.withLock { known[account] = (now(), !key.isEmpty) }
        return key.isEmpty ? nil : key
    }
    /// Whether it is there, from the last minute's answer. A run reads the secret itself.
    static func has(_ account: String) -> Bool {
        if let s = seen[account], now() - s.at < 60 { return s.there }
        return read(account) != nil
    }

    /// Keeps `value`, or deletes what is there when it is nil. What was kept is read back.
    static func write(_ account: String, _ value: String?) throws {
        defer { lock.withLock { known[account] = nil } }
        if memory != nil { memory?[account] = value; return }
        guard let value else {
            let r = tool(["delete-generic-password", "-s", service, "-a", account], nil)
            guard r.ok || r.code == 44 else { throw StudioError.value("the Keychain did not delete the key (\(r.text.trimmed.cut(120))); is it unlocked?") }      // 44: there is none
            return
        }
        let line = try command(account, value), before = read(account)
        _ = tool(["-i"], line)
        guard read(account) == value else {
            if let before, let old = try? command(account, before) { _ = tool(["-i"], old) }             // the key that worked stays
            throw StudioError.value("the Keychain did not keep the key; is it unlocked?")
        }
    }
    /// Test hook: Apple's `security`.
    static var tool: (_ args: [String], _ input: String?) -> ShResult = { Sh.run(["/usr/bin/security"] + $0, input: $1, timeout: 15) }

    /// The line that keeps a secret. `security` cuts a line after 4,096 bytes without a word, and a key in hex is twice as long.
    static func command(_ account: String, _ value: String) throws -> String {
        let plain = Rx("^[A-Za-z0-9._~+/=:-]+$").test(value) && !value.hasPrefix("-")
        let line = "add-generic-password -U -s \(service) -a \(account) -l \"Azarga: API key for \(account)\" " + (plain ? "-w \(value)" : "-X " + value.utf8.map { String(format: "%02x", $0) }.joined()) + "\n"
        guard line.utf8.count <= 4000 else { throw StudioError.value("this key is too long for the Keychain (\(value.utf8.count) characters; about \(plain ? 3800 : 1900) fit)") }
        return line
    }
}

public enum Accounts {
    public enum Mode: String { case plan, key }

    /// Test hook: GET with headers. It follows no redirect, since another host would get the key.
    static var http: (_ url: String, _ headers: [String: String]) throws -> (status: Int, data: Data) = { url, headers in
        guard NSClassFromString("XCTestCase") == nil else { throw StudioError.transport("no network in tests: \(url)") }
        guard let u = URL(string: url) else { throw StudioError.value("bad address") }
        final class Stay: NSObject, URLSessionTaskDelegate {
            func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
        }
        var ask = URLRequest(url: u, timeoutInterval: 20)
        for (k, v) in headers { ask.setValue(v, forHTTPHeaderField: k) }
        let session = URLSession(configuration: .ephemeral, delegate: Stay(), delegateQueue: nil), request = ask
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try Blocking.wait { try await session.data(for: request) }
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch { throw StudioError.transport(error.localizedDescription) }
    }

    /// Test hook: one short question to a provider's own command line, in the environment that a run has.
    static var cli: (_ bin: String, _ args: [String]) -> ShResult = start
    static func start(_ bin: String, _ args: [String]) -> ShResult { Sh.run([bin] + args, env: Providers.childEnv(), timeout: 20) }

    // ------------------------------------------------------------ what is set

    /// {mode, hint, url, limit, checked, models}; the key itself is never in it.
    public static func info(_ provider: String) -> JSON { Config.get("providers.\(provider).account") }
    /// A simulated provider (a replay, a throwaway studio) needs no key.
    public static func mode(_ provider: String) -> Mode { Config.get("providers.\(provider).sim").truthy ? .plan : Mode(rawValue: info(provider)["mode"].s) ?? .plan }
    /// What the limit of a provider counts: Claude Code reports what a run cost; the others report only tokens.
    public static func unit(_ provider: String) -> String { Providers.adapter(provider) == "claude" ? "usd" : "million tokens" }
    public static func amount(_ v: Double, _ provider: String) -> String {
        unit(provider) == "usd" ? (v == v.rounded() ? "$\(Int(min(v, 1e9)))" : String(format: "$%.2f", v)) : String(format: "%g million tokens", (v * 100).rounded() / 100)
    }

    /// Checks `key` with the provider, which costs nothing, keeps it in the Keychain and pays the provider's runs with it from now on.
    public static func use(key: String, for provider: String, url: String = "", limit: Double = 0) throws {
        guard Providers.allNames().contains(provider) else { throw StudioError.value("unknown provider \(provider)") }
        try permit(.key)
        let key = key.trimmed, base = try address(url)
        guard key.utf8.count >= 12, key.utf8.count <= 4096, key.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { throw StudioError.value("that is no API key: a key is one word of plain letters, digits and signs, and not longer than about 3,800 of them") }
        guard limit >= 0, limit.isFinite else { throw StudioError.value("a limit is a number from 0 (none) up") }
        let models = try models(provider, key, base)
        try Secrets.write(provider, key)
        try save(provider, ["mode": "key", "hint": J("…" + key.suffix(4)), "url": J(base), "limit": .double(limit), "checked": .bool(models != nil), "models": J(models ?? [])])
        try DB.audit("provider.account", actor: "owner", ["provider": J(provider), "mode": "key", "gateway": J(URL(string: base)?.host ?? ""), "limit": .double(limit)])
        _ = try? Quota.releaseWaits("\(provider) runs on an API key")
    }

    /// The key that is kept already pays again.
    public static func useKey(_ provider: String) throws {
        guard Secrets.read(provider) != nil else { throw StudioError.value("there is no API key for \(provider) in the Keychain") }
        try switchTo(.key, provider)
    }
    /// The plan pays again; the key stays, for switching back.
    public static func usePlan(_ provider: String) throws { try switchTo(.plan, provider) }
    /// The key leaves the Keychain, and the plan pays.
    public static func forget(_ provider: String) throws {
        try Secrets.write(provider, nil)
        try save(provider, ["mode": "plan"])
        try DB.audit("provider.account", actor: "owner", ["provider": J(provider), "mode": "plan", "key": "deleted"])
    }
    /// A limit as the owner types it: 25, 12.5, 12,5 or $40; nothing is no limit. "1,000" is a thousand to some and one to others, so it is asked for again.
    public static func limit(typed: String) throws -> Double {
        let t = typed.trimmed.replacingOccurrences(of: "$", with: "")
        guard !t.isEmpty else { return 0 }
        guard let v = Double(t.replacingOccurrences(of: ",", with: ".")), v >= 0, v.isFinite, !Rx(#"^[1-9]\d{0,2}[.,]\d{3}$"#).test(t) else {
            throw StudioError.value("\(typed) can be read in more than one way; write a limit like 1000 or 12.50")
        }
        return v
    }
    /// The same number to edit, without a sign or a unit.
    public static func typed(_ limit: Double) -> String { limit == limit.rounded() && limit < 1e15 ? String(Int(limit)) : String(limit) }

    public static func setLimit(_ provider: String, _ limit: Double) throws {
        guard limit >= 0, limit.isFinite else { throw StudioError.value("a limit is a number from 0 (none) up") }
        try save(provider, Connections.merged(info(provider), ["limit": .double(limit)]))
        try DB.audit("provider.account", actor: "owner", ["provider": J(provider), "limit": .double(limit)])
        _ = try? Quota.releaseWaits("\(provider) has another limit")
    }

    /// `security.sign_in` can allow only one of the two.
    private static func permit(_ mode: Mode) throws {
        guard [mode.rawValue, "any", ""].contains(Config.get("security.sign_in").s) else {
            throw StudioError.value(mode == .key ? "agents may run only on a subscription here (security.sign_in)" : "agents may run only on an API key here (security.sign_in)")
        }
    }

    private static func switchTo(_ mode: Mode, _ provider: String) throws {
        try permit(mode)
        try save(provider, Connections.merged(info(provider), ["mode": J(mode.rawValue)]))
        try DB.audit("provider.account", actor: "owner", ["provider": J(provider), "mode": J(mode.rawValue)])
        _ = try? Quota.releaseWaits("\(provider) is paid in another way")
    }
    private static func save(_ provider: String, _ account: JSON) throws {
        if Config.get("providers.\(provider).models").isNull { try Config.set("providers.\(provider).enabled", false) }      // Gemini before its first use: a key does not switch it on
        try Config.set("providers.\(provider).account", account)
    }

    /// The address of a gateway without its last slash. Only this Mac may be asked without encryption, because the key goes with every request.
    static func address(_ url: String) throws -> String {
        let t = url.trimmed
        if t.isEmpty { return "" }
        guard let u = URLComponents(string: t), let host = u.host, !host.isEmpty, u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)) else {
            throw StudioError.value("give the gateway as https://host/path, without a name, key or question mark in it")
        }
        return String(t.reversed().drop { $0 == "/" }.reversed())
    }

    /// Whether a key is one of Anthropic itself, which goes in another header than a gateway's token.
    private static func anthropic(_ key: String, _ url: String) -> Bool { url.isEmpty || key.hasPrefix("sk-ant-") }

    /// The models the key may use, as the provider lists them. nil when a gateway has no such list; a key that is refused is an error.
    static func models(_ provider: String, _ key: String, _ url: String) throws -> [String]? {
        let ask: (String, [String: String])
        switch Providers.adapter(provider) {
        case "claude": ask = ((url.isEmpty ? "https://api.anthropic.com" : url) + "/v1/models?limit=1000",
                              ["anthropic-version": "2023-06-01"].merging(anthropic(key, url) ? ["x-api-key": key] : ["Authorization": "Bearer \(key)"]) { $1 })
        case "codex": ask = ((url.isEmpty ? "https://api.openai.com/v1" : url) + "/models", ["Authorization": "Bearer \(key)"])
        default: ask = ((url.isEmpty ? "https://generativelanguage.googleapis.com" : url) + "/v1beta/models?pageSize=1000", ["x-goog-api-key": key])
        }
        let r = try http(ask.0, ask.1), who = url.isEmpty ? provider.capitalized : URL(string: url)?.host ?? "the gateway"
        let refused = String(decoding: r.data.prefix(4000), as: UTF8.self).contains("API_KEY_INVALID")          // Google answers 400 to a wrong key
        if [401, 403].contains(r.status) || refused { throw StudioError.value("\(who) refused this key (\(r.status))") }
        let list = JSON.parse(String(decoding: r.data, as: UTF8.self)).map { ($0["data"].arr + $0["models"].arr).map { firstNonEmpty($0["id"].s, $0["name"].s.replacingOccurrences(of: "models/", with: "")) } }
        if r.status == 200, let list, !list.isEmpty { return list.filter { !$0.isEmpty }.sorted() }
        guard url.isEmpty else { return nil }
        throw StudioError.value("\(who) did not answer as expected (\(r.status)); try again later")
    }

    // ------------------------------------------------------------ a run

    /// The provider whose run is being started, for `Providers.stream`.
    @TaskLocal static var running = ""

    /// What pays instead of the key when it is in a run's environment.
    private static let payers = [
        "claude": ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"],
        "codex": ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_BASE_URL"],
        "gemini": ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS", "GOOGLE_GENAI_USE_VERTEXAI", "GOOGLE_GENAI_USE_GCA", "GOOGLE_GEMINI_BASE_URL"],
    ]

    /// Whether a variable of this name changes an agent's command line itself: who pays, which programs it finds, where its files are.
    static func steers(_ name: String) -> Bool {
        let n = name.uppercased()
        return payers.values.contains { $0.contains(n) } || ["PATH", "HOME", "SHELL", "TMPDIR", "USER", "NODE_OPTIONS", "CODEX_HOME", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].contains(n)
            || ["ANTHROPIC_", "CLAUDE", "GEMINI_", "GAME_STUDIO_", "DYLD_"].contains { n.hasPrefix($0) }
    }

    /// Arguments and environment of a run, so that it is paid as the owner chose. Without its key it fails: it never goes on the plan instead.
    static func prepare(_ provider: String, _ args: [String], _ env: [String: String]) throws -> (args: [String], env: [String: String]) {
        guard !provider.isEmpty else { return (args, env) }
        let gemini = Providers.adapter(provider) == "gemini"
        guard mode(provider) == .key else { return gemini ? try GeminiHome.prepare(args, env, keyed: false) : (args, env) }
        guard let key = Secrets.read(provider) else { throw StudioError.value("the API key for \(provider) is not in the Keychain; add it again under Connections, or switch to the plan there") }
        let url = info(provider)["url"].s, adapter = Providers.adapter(provider)
        var args = args, env = env.filter { !(payers[adapter] ?? []).contains($0.key) }
        switch adapter {
        case "claude":
            env[anthropic(key, url) ? "ANTHROPIC_API_KEY" : "ANTHROPIC_AUTH_TOKEN"] = key
            if !url.isEmpty { env["ANTHROPIC_BASE_URL"] = url }
        case "codex":
            env["CODEX_API_KEY"] = key
            if !url.isEmpty, let at = args.firstIndex(of: "exec") { args.insert(contentsOf: ["-c", "openai_base_url=\(J(url).dump())"], at: at + 1) }
        default:
            env["GEMINI_API_KEY"] = key
            if !url.isEmpty { env["GOOGLE_GEMINI_BASE_URL"] = url }
            return try GeminiHome.prepare(args, env, keyed: true)       // it takes the way of signing in that its owner chose before any key
        }
        return (args, env)
    }

    // ------------------------------------------------------------ the limit

    private static func month(_ t: Double = now()) -> String { fmtTime(t, "yyyy-MM") }
    /// What the key paid this month: usd, tokens, runs.
    public static func spent(_ provider: String) -> JSON { ((try? DB.kvGet("api_spend")) ?? [:])[provider][month()] }

    static func add(_ provider: String, usd: Double, tokens: Int) {
        try? DB.kvChange("api_spend") { all in
            var months = all[provider].obj, m = months[month()] ?? [:]
            m = ["usd": .double(m["usd"].dbl + usd), "tokens": J(m["tokens"].int + tokens), "runs": J(m["runs"].int + 1)]
            months[month()] = m
            all[provider] = .object(months.filter { $0.key > month(now() - 370 * 86400) })
        }
    }

    /// A run that was stopped, or ran out of time, reports nothing. It counts like an average run of the month, so that a limit still holds.
    static func addUnknown(_ provider: String) {
        let s = spent(provider), n = max(1, s["runs"].dbl)
        add(provider, usd: s["usd"].dbl / n, tokens: Int(s["tokens"].dbl / n))
    }

    /// How much of the limit is used, in percent; 0 without one.
    public static func usedPct(_ provider: String) -> Double {
        let limit = info(provider)["limit"].dbl, s = spent(provider)
        return limit <= 0 ? 0 : min(100, 100 * (unit(provider) == "usd" ? s["usd"].dbl : s["tokens"].dbl / 1e6) / limit)
    }

    /// What the key paid this month, for people: "$3.20 of $25 this month".
    public static func words(_ provider: String) -> String {
        let limit = info(provider)["limit"].dbl, s = spent(provider)
        return amount(unit(provider) == "usd" ? s["usd"].dbl : s["tokens"].dbl / 1e6, provider) + (limit > 0 ? " of \(amount(limit, provider))" : "") + " this month"
    }
    private static var nextMonth: Double { Calendar.current.dateInterval(of: .month, for: Date())?.end.timeIntervalSince1970 ?? now() + 86400 }

    /// The key's month as a row of `Quota.report`.
    static func row(_ provider: String) -> JSON {
        let limited = info(provider)["limit"].dbl > 0
        return ["pool": J("\(provider)_key"), "win": "month", "plan": "", "used_pct": limited ? .double(usedPct(provider)) : .null, "resets_at": limited ? .double(nextMonth) : .null,
                "throttle": "-", "label": "counted", "billing": "key", "source": "what the studio's own runs cost", "members": J(words(provider))]
    }

    /// Whether a run may start on the key, in the form of `Quota.providerState`.
    static func state(_ provider: String) -> JSON {
        let used = usedPct(provider)
        if !Secrets.has(provider) { return ["eligible": false, "reason": "its API key is not in the Keychain", "until": nil, "headroom": 0, "label": "n/a"] }
        guard used >= 100 else { return ["eligible": true, "reason": "ok", "until": nil, "headroom": .double(round1(100 - used)), "label": "counted"] }
        return ["eligible": false, "reason": J("the limit of \(amount(info(provider)["limit"].dbl, provider)) a month for its API key is used up"), "until": .double(nextMonth), "headroom": 0, "label": "counted"]
    }

    // ------------------------------------------------------------ the command line

    /// What is on this Mac for a provider: installed, version, path, and who is signed in, in words without a name or address. Starts its command line.
    public static func look(_ provider: String) -> JSON {
        let bin = Config.findBin(provider), adapter = Providers.adapter(provider), keyed = mode(provider) == .key
        guard !bin.isEmpty else { return ["installed": false, "ok": false, "say": "not installed", "at": .double(now())] }
        var out: JSON = ["installed": true, "path": J(bin), "version": J(Rx(#"\d+(?:\.\d+)+"#).first(cli(bin, ["--version"]).text)?[0] ?? ""), "at": .double(now())]
        var login = "", ok = false
        switch adapter {
        case "claude":
            let j = JSON.parse(cli(bin, ["auth", "status", "--json"]).out) ?? [:], clouds = ["bedrock": "Amazon Bedrock", "vertex": "Google Cloud", "foundry": "Microsoft Foundry"]
            ok = j["loggedIn"].truthy
            login = clouds[j["apiProvider"].s] ?? (!j["subscriptionType"].s.isEmpty ? "\(j["subscriptionType"].s.capitalized) plan" : j["authMethod"].s == "claude.ai" ? "Claude plan" : "API key of the command line")
            if !j["orgName"].s.contains("@") { out["organisation"] = j["orgName"] }     // an organisation of one person is named after the address
        case "codex":
            let r = cli(bin, ["login", "status"])
            ok = r.ok && Rx("logged in", ci: true).test(r.text) && !Rx("not logged in", ci: true).test(r.text)
            login = Rx("api key", ci: true).test(r.text) ? "API key of the command line" : "ChatGPT plan"
        default:
            // Gemini CLI has no command that tells. Its settings name the way it signs in, not whether that still works.
            let way = JSON.parse(Files.read(Files.join(Connections.home, ".gemini/settings.json")) ?? "")?["security"]["auth"]["selectedType"].s ?? ""
            ok = !way.isEmpty; out["checked"] = false
            login = ["oauth-personal": "Google account", "gemini-api-key": "API key of the command line", "vertex-ai": "Google Cloud"][way] ?? way
        }
        if keyed { ok = Secrets.read(provider) != nil; login = "API key " + info(provider)["hint"].s; out["organisation"] = nil; out["checked"] = info(provider)["checked"] }
        out["ok"] = .bool(ok)
        out["login"] = J(ok ? login : "")
        out["say"] = J(ok ? login : keyed ? "its API key is not in the Keychain" : "not signed in")
        return out
    }
}

/// Counts what each attempt of a run on an API key cost.
struct Metered: SyncAgentBackend {
    /// What ended sooner without a report was refused, or never began, and cost nothing.
    static let brief = 20.0
    /// Test hook.
    static var clock: () -> Double = now
    let inner: Provider
    var name: String { inner.name }
    func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
        guard Accounts.mode(name) == .key else { return try inner.run(spec, onSession: onSession) }
        let began = Self.clock(), r: RunResult
        do { r = try inner.run(spec, onSession: onSession) } catch {
            if Self.clock() - began >= Self.brief { Accounts.addUnknown(name) }
            throw error
        }
        let tokens = r.usage["input"].int + r.usage["output"].int
        if r.costUsd == nil, tokens == 0 { if Self.clock() - began >= Self.brief { Accounts.addUnknown(name) } }
        else { Accounts.add(name, usd: r.costUsd ?? 0, tokens: tokens) }
        return r
    }
}
