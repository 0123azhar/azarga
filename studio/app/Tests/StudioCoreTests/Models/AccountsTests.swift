// A provider that runs on the owner's API key: the key is checked, kept in the Keychain only, given to that provider's runs only, and stops at its limit.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
import Foundation
@testable import StudioCore
import XCTest

final class AccountsTests: Base {
    private let secret = "sk-ant-api03-abcdefghij-WXYZ"
    override func setUp() {
        super.setUp()
        Secrets.memory = [:]
        for p in Config.get("providers").obj.keys { try! Config.set("providers.\(p).sim", false) }        // a simulated provider needs no key
        Accounts.http = { url, _ in throw StudioError.transport("no network in tests: \(url)") }
        Accounts.cli = { _, _ in ShResult(code: 1, out: "", err: "no command line in tests") }
    }
    private func answer(_ status: Int, _ body: String) { Accounts.http = { _, _ in (status, Data(body.utf8)) } }
    private func useKey(_ provider: String = "claude", _ key: String? = nil, url: String = "", limit: Double = 0) throws {
        answer(200, provider == "gemini" ? #"{"models": [{"name": "models/gemini-3.5-flash"}]}"# : #"{"data": [{"id": "claude-opus-5-5"}, {"id": "gpt-5.6-sol"}]}"#)
        try Accounts.use(key: key ?? secret, for: provider, url: url, limit: limit)
    }

    func testAKeyIsCheckedBeforeItIsKept() throws {
        var asked: [(String, [String: String])] = []
        Accounts.http = { asked.append(($0, $1)); return (401, Data(#"{"error": "invalid x-api-key"}"#.utf8)) }
        XCTAssertThrowsError(try Accounts.use(key: secret, for: "claude")) { XCTAssertTrue("\($0)".contains("refused"), "\($0)"); XCTAssertFalse("\($0)".contains(self.secret)) }
        XCTAssertEqual(Accounts.mode("claude"), .plan)
        XCTAssertEqual(Secrets.memory, [:])
        XCTAssertEqual(asked.first?.0, "https://api.anthropic.com/v1/models?limit=1000")
        XCTAssertEqual(asked.first?.1["x-api-key"], secret)
        try useKey()
        XCTAssertEqual(Accounts.mode("claude"), .key)
        XCTAssertEqual(Accounts.info("claude")["models"].strings, ["claude-opus-5-5", "gpt-5.6-sol"])
        XCTAssertEqual(Accounts.info("claude")["hint"].s, "…WXYZ")
        XCTAssertFalse(Files.read(Files.join(Config.gsHome(), "studio", "config.json"))!.contains("abcdefghij"), "only the Keychain has the key")
        XCTAssertFalse(try DB.q("SELECT data FROM audit").contains { $0["data"].s.contains("abcdefghij") })
        for bad in ["", "short", "two words here", "line\nbreak-in-key", "ключ-ключ-ключ"] { XCTAssertThrowsError(try useKey("claude", bad), bad) }
        for bad in ["http://gateway.example.com", "ftp://x", "https://user:pw@x.example", "https://x.example/v1?key=1", "nonsense"] { XCTAssertThrowsError(try useKey("claude", nil, url: bad), bad) }
        XCTAssertNoThrow(try useKey("claude", nil, url: "http://localhost:4000"))
    }

    /// A gateway of a company may have no list of models. Its key is kept, and the page says that nobody could check it.
    func testAGatewayWithoutAListIsKeptUnchecked() throws {
        answer(404, "")
        try Accounts.use(key: "company-token-1234", for: "claude", url: "https://llm.example.com/")
        XCTAssertFalse(Accounts.info("claude")["checked"].truthy)
        let (_, env) = try Accounts.prepare("claude", ["claude", "-p"], ["PATH": "/bin"])
        XCTAssertEqual(env["ANTHROPIC_BASE_URL"], "https://llm.example.com")
        XCTAssertEqual(env["ANTHROPIC_AUTH_TOKEN"], "company-token-1234", "a gateway's own token is a bearer token")
        XCTAssertNil(env["ANTHROPIC_API_KEY"])
        answer(500, "")
        XCTAssertThrowsError(try Accounts.use(key: secret, for: "claude"), "the provider itself has a list, so this is no answer")
    }

    func testOnlyTheRunsOfThatProviderGetTheKey() throws {
        let shell = ["PATH": "/bin", "ANTHROPIC_API_KEY": "from-the-shell", "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_OAUTH_TOKEN": "t"]
        XCTAssertEqual(try Accounts.prepare("claude", ["claude"], shell).env, shell, "on the plan nothing changes")
        try useKey()
        let run = try Accounts.prepare("claude", ["claude", "-p"], shell)
        XCTAssertEqual(run.env, ["PATH": "/bin", "ANTHROPIC_API_KEY": secret], "what would be billed otherwise is taken out")
        XCTAssertEqual(run.args, ["claude", "-p"])
        XCTAssertEqual(try Accounts.prepare("codex", ["codex", "exec"], ["PATH": "/bin"]).env, ["PATH": "/bin"])

        try useKey("codex", "sk-proj-openai-1234", url: "https://eu.api.example.com/v1")
        let codex = try Accounts.prepare("codex", ["codex", "exec", "--json"], ["OPENAI_API_KEY": "x"])
        XCTAssertEqual(codex.env, ["CODEX_API_KEY": "sk-proj-openai-1234"])
        XCTAssertEqual(codex.args, ["codex", "exec", "-c", "openai_base_url=\"https://eu.api.example.com/v1\"", "--json"])

        try useKey("gemini", "AIzaSy-google-1234")
        let gemini = try geminiRun(["GOOGLE_API_KEY": "x"])
        XCTAssertEqual(gemini.env["GEMINI_API_KEY"], "AIzaSy-google-1234")
        XCTAssertNil(gemini.env["GOOGLE_API_KEY"])
        XCTAssertEqual(gemini.settings["security"]["auth"]["selectedType"].s, "gemini-api-key", "a Google sign-in of the owner would win otherwise")
    }

    private func geminiRun(_ env: [String: String] = [:]) throws -> (args: [String], env: [String: String], settings: JSON, dir: String) {
        let file = Files.join(tmp, "run-\(randomHex(4))", "settings.json"), before = GeminiHome.own
        defer { GeminiHome.own = before }
        GeminiHome.own = { Files.join(self.tmp, "own") }
        try Files.write(Files.join(tmp, "own", "settings.json"), "{\n  // mine\n  \"ui\": {\"theme\": \"x\"}, \"security\": {\"auth\": {\"selectedType\": \"oauth-personal\"}}, \"mcpServers\": {\"mine\": {}}\n}")
        try Files.write(Files.join(tmp, "own", "oauth_creds.json"), "{}")
        try Files.write(file, #"{"mcpServers": {"studio": {"command": "s"}}}"#)
        let r = try Accounts.prepare("gemini", ["/usr/bin/env", "GEMINI_CLI_SYSTEM_SETTINGS_PATH=\(file)", "gemini", "-p", "x"], env)
        let dir = Files.join(try XCTUnwrap(r.env["GEMINI_CLI_HOME"]), ".gemini")
        return (r.args, r.env, try XCTUnwrap(JSON.parse(Files.read(Files.join(dir, "settings.json")))), dir)
    }

    /// Gemini CLI 0.68 skipped the settings that were passed to it, and with them all tools of the studio, and did not start in the studio's folders.
    func testARunOfGeminiHasAHomeOfItsOwn() throws {
        let r = try geminiRun(), again = try geminiRun()
        XCTAssertEqual(r.args, ["/usr/bin/env", "gemini", "-p", "x"])
        XCTAssertEqual(r.env["GEMINI_CLI_TRUST_WORKSPACE"], "true")
        XCTAssertEqual(r.settings["mcpServers"].obj.keys.sorted(), ["studio"], "the run's servers and none of the owner's")
        XCTAssertEqual([r.settings["security"]["auth"]["selectedType"].s, r.settings["ui"]["theme"].s], ["oauth-personal", "x"], "signed in as its owner is")
        XCTAssertTrue(Files.exists(Files.join(r.dir, "oauth_creds.json")))
        try Files.write(Files.join(r.dir, "tmp", "chat.json"), "1")
        XCTAssertEqual(Files.read(Files.join(again.dir, "tmp", "chat.json")), "1", "a later run finds the conversation")
        try FileManager.default.removeItem(atPath: (r.dir as NSString).deletingLastPathComponent)
        XCTAssertTrue(Files.exists(Files.join(tmp, "own", "oauth_creds.json")), "a run that is tidied up takes nothing of its owner's with it")
    }

    /// The whole way: a command line that prints its environment is started as a run starts it.
    func testARunIsStartedWithTheKey() throws {
        try useKey()
        let script = Files.join(tmp, "claude")
        try Files.write(script, "#!/bin/sh\necho \"key=$ANTHROPIC_API_KEY\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        func lines(_ host: BackendHost) throws -> [String] {
            var out: [String] = []
            _ = try host.stream([script], stdin: "", cwd: tmp, timeoutS: 20, run: nil) { out.append($0) }
            return out
        }
        XCTAssertEqual(try lines(StudioBackendHost("claude")), ["key=\(secret)"])
        XCTAssertEqual(try lines(StudioBackendHost("codex")), ["key="])
        Secrets.memory = [:]                                    // deleted in Keychain Access
        XCTAssertThrowsError(try lines(StudioBackendHost("claude")), "never on the plan instead") { XCTAssertTrue("\($0)".contains("Keychain"), "\($0)") }
        XCTAssertEqual(try Quota.providerState("claude")["eligible"], false)
    }

    func testTheMonthlyLimitStopsNewRuns() throws {
        try Quota.record("claude_sub", "seven_day", 99, now() + 9999, "provider-reported", "t")
        XCTAssertFalse(try Quota.providerState("claude")["eligible"].truthy)
        try useKey(limit: 10)
        XCTAssertTrue(try Quota.providerState("claude")["eligible"].truthy, "a key has no weekly window")
        struct Paid: SyncAgentBackend {
            var name = "claude"
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
                var r = RunResult(ok: true, provider: name); r.costUsd = 6; r.usage = ["input": 1000, "output": 500]; return r
            }
        }
        _ = try Metered(inner: Paid()).run(RunSpec(prompt: "x", cwd: tmp), onSession: nil)
        XCTAssertEqual(Accounts.spent("claude")["usd"].dbl, 6)
        XCTAssertEqual(try Quota.providerState("claude")["headroom"].dbl, 40)
        _ = try Metered(inner: Paid()).run(RunSpec(prompt: "x", cwd: tmp), onSession: nil)
        let full = try Quota.providerState("claude")
        XCTAssertFalse(full["eligible"].truthy)
        XCTAssertTrue(full["reason"].s.contains("$10"), full["reason"].s)
        XCTAssertGreaterThan(full["until"].dbl, now(), "until next month")
        try Accounts.usePlan("claude")
        _ = try Metered(inner: Paid()).run(RunSpec(prompt: "x", cwd: tmp), onSession: nil)
        XCTAssertEqual(Accounts.spent("claude")["usd"].dbl, 12, "the plan is not billed by the run")
        XCTAssertTrue(try Quota.providerState("claude")["reason"].s.contains("used"), "the plan's own windows count again")
    }

    /// While a key pays, the plan's windows say nothing about whether work can start, so Usage shows the key's month instead.
    func testUsageCountsTheKeyAndNotThePlan() throws {
        try fresh("claude_sub", 40)
        func rows() throws -> [JSON] { try Quota.grouped { $0 }.first { $0["provider"].s == "claude" }!["rows"].arr }
        XCTAssertTrue(try rows().contains { $0["pool"].s == "claude_sub" })
        try useKey(limit: 10)
        Accounts.add("claude", usd: 2.5, tokens: 100)
        let r = try rows()
        XCTAssertEqual(r.map { $0["pool"].s }, ["claude_key"])
        XCTAssertEqual(r[0]["used_pct"].dbl, 25)
        XCTAssertGreaterThan(r[0]["resets_at"].dbl, now())
        XCTAssertEqual(r[0]["members"].s, "$2.50 of $10 this month")
        XCTAssertEqual(Quota.windowName(r[0]["win"].s), "monthly limit")
        let said = CLI.main(["usage", "--pool", "claude_key"])
        XCTAssertTrue(said.out.contains("used    25%") && said.out.contains("$2.50 of $10 this month"), said.out)
        XCTAssertNotEqual(CLI.main(["usage", "--pool", "claude_key", "--stop-at", "20"]).code, 0, "a round of work can stop at the key's limit too")
        try Accounts.setLimit("claude", 0)
        XCTAssertTrue(try rows()[0]["used_pct"].isNull)
        try Accounts.usePlan("claude")
        XCTAssertTrue(try rows().contains { $0["pool"].s == "claude_sub" })
    }

    /// The owner adds a key because the plan is used up, so the plan's limit must not stop the key, nor the key's the plan.
    func testALimitStopsOnlyWhatItBelongsTo() throws {
        try Quota.markThrottled("claude", now() + 5 * 86400, "weekly limit")
        XCTAssertEqual(try Quota.providerState("claude")["reason"].s, "throttled")
        try useKey()
        XCTAssertTrue(try Quota.providerState("claude")["eligible"].truthy)
        try Quota.markThrottled("claude", now() + 600, "429 on the key")
        XCTAssertEqual(try Quota.providerState("claude")["reason"].s, "throttled")
        try DB.kvChange("throttle") { $0["claude"] = nil }                                 // the plan's week is over
        try Accounts.usePlan("claude")
        XCTAssertNotEqual(try Quota.providerState("claude")["reason"].s, "throttled")
    }

    /// Whoever saves a key has not switched the provider on yet, and without models it could not work.
    func testAKeyDoesNotSwitchAProviderOn() throws {
        try Config.unset("providers.gemini")
        try useKey("gemini", "AIzaSy-google-1234")
        XCTAssertFalse(Providers.names().contains("gemini"))
        XCTAssertEqual(Accounts.mode("gemini"), .key)
        try useKey()
        XCTAssertTrue(Providers.names().contains("claude"), "one that is on stays on")
    }

    /// A replay and a throwaway studio have the owner's settings and not the owner's Keychain.
    func testASimulatedProviderNeedsNoKey() throws {
        try useKey()
        Secrets.memory = [:]; Secrets.seen = [:]
        XCTAssertFalse(try Quota.providerState("claude")["eligible"].truthy)
        try Config.set("providers.claude.sim", true)
        XCTAssertTrue(try Quota.providerState("claude")["eligible"].truthy)
    }

    /// A run that ran out of time tells no cost. With nothing counted, a limit would never be reached.
    func testARunWithoutAReportCountsLikeAnAverageOne() throws {
        struct Ends: SyncAgentBackend {
            let name = "claude", how: String
            func run(_ spec: RunSpec, onSession: (@Sendable (String) -> Void)?) throws -> RunResult {
                if how == "cancelled" { throw SwilError.cancelled }
                var r = RunResult(ok: false, provider: "claude")
                if how == "reported" { r.costUsd = 3 }
                return r
            }
        }
        try useKey(limit: 10)
        var time = 0.0
        Metered.clock = { time += 60; return time }
        defer { Metered.clock = now }
        func end(_ how: String) { _ = try? Metered(inner: Ends(how: how)).run(RunSpec(prompt: "x", cwd: tmp), onSession: nil) }
        end("reported"); end("timeout"); end("cancelled")
        XCTAssertEqual(Accounts.spent("claude")["usd"].dbl, 9)
        XCTAssertEqual(Accounts.spent("claude")["runs"].int, 3)
        Metered.clock = { time += 0.5; return time }
        end("timeout")
        XCTAssertEqual(Accounts.spent("claude")["usd"].dbl, 9, "what was refused at once cost nothing")
    }

    /// Apple's `security` cuts a long line and says nothing, and a key that is still there must not be called deleted.
    func testTheKeychainDoesWhatIsSaid() throws {
        let tool = Secrets.tool
        defer { Secrets.tool = tool; Secrets.memory = [:]; Secrets.seen = [:] }
        XCTAssertTrue(try Secrets.command("claude", String(repeating: "a", count: 3500)).contains(" -w aaa"), "a token of a gateway can be this long")
        XCTAssertThrowsError(try Secrets.command("claude", String(repeating: "a", count: 4096)))
        XCTAssertThrowsError(try Secrets.command("claude", String(repeating: "\"", count: 2100)))
        XCTAssertTrue(try Secrets.command("claude", "a\"b;c$d'e").contains(" -X 6122623b63246427"), "nothing of a key is read as a command")
        XCTAssertTrue(try Secrets.command("claude", "-starts-with-a-dash").contains(" -X "))
        Secrets.memory = nil
        var kept = "the-key-that-works", lines: [String] = []
        Secrets.tool = { args, input in
            if args[0] == "find-generic-password" { return ShResult(code: 0, out: kept, err: "") }
            if args[0] == "delete-generic-password" { return ShResult(code: 36, out: "", err: "interaction is not allowed") }
            lines.append(input ?? ""); kept = lines.count == 1 ? "cut" : "the-key-that-works"
            return ShResult(code: 0, out: "", err: "")
        }
        XCTAssertThrowsError(try Secrets.write("claude", "a-new-key-1234"))
        XCTAssertTrue(lines.last!.contains("-w the-key-that-works"), "the old one is put back")
        XCTAssertThrowsError(try Secrets.write("claude", nil), "it is still there")
        Secrets.tool = { _, _ in ShResult(code: 44, out: "", err: "not found") }
        XCTAssertNoThrow(try Secrets.write("claude", nil))
    }

    /// A company that types "1,000" must not get a limit of one dollar.
    func testHowALimitIsTyped() throws {
        for (typed, v) in [("25", 25.0), (" 12.5 ", 12.5), ("12,5", 12.5), ("$40", 40), ("", 0), ("0", 0), ("1000", 1000), ("0.500", 0.5), ("2500000", 2_500_000)] {
            XCTAssertEqual(try Accounts.limit(typed: typed), v, typed)
        }
        for typed in ["1,000", "1.000", "25,000", "1,000,000", "-5", "nan", "inf", "ten"] { XCTAssertThrowsError(try Accounts.limit(typed: typed), typed) }
        for v in [25, 12.5, 1_234_567, 0.75] { XCTAssertEqual(try Accounts.limit(typed: Accounts.typed(v)), v) }
    }

    func testBackToThePlanAndForgetting() throws {
        try useKey()
        XCTAssertTrue(Providers.authenticationStatus("claude")["authenticated"].truthy, "a key needs no sign-in")
        try Accounts.usePlan("claude")
        XCTAssertEqual(Accounts.mode("claude"), .plan)
        XCTAssertEqual(Secrets.memory?.count, 1, "kept, to switch back")
        try Accounts.useKey("claude")
        XCTAssertEqual(Accounts.mode("claude"), .key)
        try Accounts.forget("claude")
        XCTAssertEqual(Secrets.memory, [:])
        XCTAssertEqual(Accounts.mode("claude"), .plan)
        XCTAssertThrowsError(try Accounts.useKey("claude"), "there is none any more")
        XCTAssertThrowsError(try Accounts.use(key: secret, for: "nobody"))
    }

    private static let ask = Accounts.cli
    override class func setUp() { super.setUp(); _ = ask }                              // as it is before a test takes its place
    /// A key in the shell that started the studio does not reach a run, so it must not count when the page asks who is signed in.
    func testItIsAskedInTheEnvironmentOfARun() {
        setenv("ANTHROPIC_API_KEY", "from-the-shell", 1)
        defer { unsetenv("ANTHROPIC_API_KEY") }
        let said = Self.ask("/usr/bin/env", []).out
        XCTAssertTrue(said.contains("PATH="))
        XCTAssertFalse(said.contains("from-the-shell"))
    }

    /// What each command line says about its login, without the parts that are private.
    func testWhoIsSignedIn() throws {
        Config.binOverride = { "/x/\($0)" }
        defer { Config.binOverride = nil }
        Accounts.cli = { _, args in
            args.contains("--version") ? ShResult(code: 0, out: "2.1.353 (Claude Code)\n", err: "")
                : ShResult(code: 0, out: #"{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "email": "a@b.example", "orgName": "Acme", "subscriptionType": "max"}"#, err: "")
        }
        let claude = Accounts.look("claude")
        XCTAssertEqual([claude["version"].s, claude["login"].s, claude["organisation"].s], ["2.1.353", "Max plan", "Acme"])
        XCTAssertFalse(claude.dump().contains("a@b.example"))
        Accounts.cli = { _, _ in ShResult(code: 0, out: #"{"loggedIn": true, "authMethod": "claude.ai", "orgName": "a@b.example's Organization", "subscriptionType": "pro"}"#, err: "") }
        XCTAssertFalse(Accounts.look("claude").dump().contains("a@b.example"), "an organisation of one person has that person's address as its name")
        Accounts.cli = { _, args in args.contains("--version") ? ShResult(code: 0, out: "codex-cli 0.169.0", err: "") : ShResult(code: 0, out: "", err: "Logged in using an API key - sk-proj-***ABCDE") }
        XCTAssertEqual([Accounts.look("codex")["version"].s, Accounts.look("codex")["login"].s], ["0.169.0", "API key of the command line"])
        XCTAssertFalse(Accounts.look("codex").dump().contains("ABCDE"))
        Accounts.cli = { _, _ in ShResult(code: 1, out: "", err: "Not logged in") }
        XCTAssertFalse(Accounts.look("codex")["ok"].truthy)
        Config.binOverride = { _ in "" }
        XCTAssertFalse(Accounts.look("codex")["installed"].truthy)
    }
}
