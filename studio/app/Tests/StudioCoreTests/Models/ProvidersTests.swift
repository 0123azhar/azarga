// Port of tests/test_providers.py and tests/test_schemas.py: argument building and event parsing with event shapes captured from
// real runs on 2026-11-14 (claude 2.1.322, codex-cli 0.167.0-alpha.3.2). No provider is launched.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainStore

final class ProvidersTests: Base {
    var rl = CODEX_RL
    private var oldStream = Providers.streamer, oldRpc = Quota.rpc

    override func setUpWithError() throws {
        try super.setUpWithError()
        oldStream = Providers.streamer
        oldRpc = Quota.rpc
        addTeardownBlock { [previous = Config.binOverride] in Config.binOverride = previous }
        Config.binOverride = { "/bin/\($0)" }
        rl = CODEX_RL
        Quota.rpc = { [unowned self] calls, _ in calls.count == 2 ? [["account": ["planType": "plus"]], rl] : [rl] }
        try Config.set("usage_fallback.codex", "always")                         // no Keychain in tests: post-run reads use the app-server
    }

    override func tearDownWithError() throws {
        Providers.streamer = oldStream
        Quota.rpc = oldRpc
        try super.tearDownWithError()
    }

    func spec(_ edit: (inout RunSpec) -> Void = { _ in }) -> RunSpec {
        var s = RunSpec(prompt: "p", cwd: "/tmp")
        s.tier = "cheap"
        s.outSchema = ["type": "object"]
        edit(&s)
        return s
    }

    func testClaudeArgsAndParse() throws {
        let fs = FakeStream([["type": "rate_limit_event", "rate_limit_info": CLAUDE_RL],
                             ["type": "result", "is_error": false, "result": "", "session_id": "S1", "structured_output": ["answer": "OK"],
                              "usage": ["input_tokens": 2, "cache_creation_input_tokens": 1200, "cache_read_input_tokens": 0, "output_tokens": 76],
                              "total_cost_usd": 0.0004]])
        fs.install()
        let r = try Claude().run(spec { $0.persist = false }, onSession: nil)
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.data, ["answer": "OK"]); XCTAssertEqual(r.sessionId, "S1"); XCTAssertEqual(r.usage["input"].int, 1202)
        XCTAssertTrue(fs.args.contains("--no-session-persistence"))
        XCTAssertEqual(fs.after("--model"), "haiku")
        XCTAssertTrue(fs.args.contains("--session-id"))
        XCTAssertFalse(fs.args.contains("--effort"))
        XCTAssertEqual(try Quota.latest("claude_sub")["five_hour"]?["used_pct"].dbl, 25.0)
        _ = try Claude().run(spec { $0.resumeId = "S1" }, onSession: nil)
        XCTAssertEqual(fs.after("--resume"), "S1")
        XCTAssertFalse(fs.args.contains("--session-id"))
    }

    func testClaudeRejectedEventThrottles() throws {
        var bad = CLAUDE_RL
        bad["status"] = "rejected"
        FakeStream([["type": "rate_limit_event", "rate_limit_info": bad],
                    ["type": "result", "is_error": true, "result": "Claude usage limit reached"]], code: 1).install()
        XCTAssertTrue(try Claude().run(spec(), onSession: nil).throttled)
        let throttle = try DB.kvGet("throttle")["claude"]
        XCTAssertGreaterThan(throttle["until"].dbl, now())
        XCTAssertFalse(throttle["known_reset"].truthy)
        XCTAssertFalse(try Quota.providerState("claude")["eligible"].truthy)
    }

    func testCodexArgsResumeOrderAndEphemeral() throws {
        let fs = FakeStream([["type": "thread.started", "thread_id": "T1"],
                             ["type": "item.completed", "item": ["type": "agent_message", "text": "{\"answer\":\"OK\"}"]],
                             ["type": "turn.completed", "usage": ["input_tokens": 14702, "cached_input_tokens": 0, "output_tokens": 19]]])
        fs.install()
        let seen = Locked<[String]>([])
        let r = try Codex().run(spec { $0.persist = false }) { seen.v.append($0) }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.data, ["answer": "OK"]); XCTAssertEqual(seen.v, ["T1"])
        var a = fs.args
        XCTAssertEqual(a[1], "exec")
        XCTAssertTrue(a.contains("--ephemeral"))
        XCTAssertEqual(fs.after("-m"), "gpt-5.6-luna")
        XCTAssertTrue(a.contains("model_reasoning_effort=\"low\""))
        XCTAssertEqual(fs.after("-s"), "read-only")
        _ = try Codex().run(spec { $0.resumeId = "T1"; $0.tools = ["write"] }, onSession: nil)
        a = fs.args
        XCTAssertEqual(Array(a[1...2]), ["exec", "resume"])
        XCTAssertFalse(a.contains("-C"))
        XCTAssertFalse(a.contains("-s"))
        XCTAssertTrue(a.contains("sandbox_mode=\"workspace-write\""))
        XCTAssertEqual(Array(a.suffix(2)), ["T1", "-"])                           // options before SESSION_ID PROMPT
    }

    func testCodexToolErrorKeepsTheToolsOwnText() throws {
        let call: JSON = ["id": "c1", "type": "mcp_tool_call", "server": "studio", "tool": "apple_build"]
        var done = call
        done["status"] = "failed"
        done["result"] = ["content": [["type": "text", "text": "FAIL: apple_build: missing argument 'platform'"]]]
        FakeStream([["type": "item.started", "item": call], ["type": "item.completed", "item": done],
                    ["type": "item.completed", "item": ["type": "agent_message", "text": "{\"answer\":\"OK\"}"]],
                    ["type": "turn.completed", "usage": ["input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1]]]).install()
        let r = try Codex().run(spec(), onSession: nil)
        XCTAssertEqual(r.tools.first?["name"].s, "mcp__studio__apple_build")
        XCTAssertEqual(r.tools.first?["error"].s, "FAIL: apple_build: missing argument 'platform'")   // not a bare "failed"
    }

    func testCodexTempdirRemovedOnEveryExit() throws {
        let completed: [JSON] = [["type": "item.completed", "item": ["type": "agent_message", "text": "{\"answer\":\"OK\"}"]],
                                 ["type": "turn.completed", "usage": ["input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1]]]
        let cases: [(String, FakeStream, Bool)] = [("success", FakeStream(completed), false),
                                                   ("failure", FakeStream([["type": "error", "message": "failed"]], code: 1), false),
                                                   ("timeout", FakeStream([], why: "timeout"), false),
                                                   ("cancelled", FakeStream([], why: "cancelled"), true)]
        for (name, stream, throwsCancelled) in cases {
            stream.install()
            if throwsCancelled { XCTAssertThrowsError(try Codex().run(spec(), onSession: nil), name) }
            else { _ = try Codex().run(spec(), onSession: nil) }
            let out = try XCTUnwrap(stream.after("-o"), name)
            XCTAssertFalse(Files.exists((out as NSString).deletingLastPathComponent), name)
        }
    }

    func testCodexMcpToolsPreapproved() throws {
        let fs = FakeStream([["type": "turn.completed", "usage": ["input_tokens": 1, "output_tokens": 1]]])
        fs.install()
        _ = try Codex().run(spec { $0.mcpRole = "qa"; $0.project = "demo"; $0.workId = 1 }, onSession: nil)
        XCTAssertTrue(fs.args.contains("mcp_servers.studio.default_tools_approval_mode=\"approve\""))
    }

    func testCodexReachedWeeklyLimitUsesWeeklyReset() throws {
        let weeklyReset = floor(now()) + 7 * 86_400
        rl["rateLimits"]["primary"]["resetsAt"] = J(weeklyReset - 6 * 86_400)
        rl["rateLimits"]["secondary"]["resetsAt"] = J(weeklyReset)
        rl["rateLimits"]["secondary"]["usedPercent"] = 100
        rl["rateLimits"]["rateLimitReachedType"] = "rate_limit_reached"
        FakeStream([["type": "turn.failed", "error": ["message": "You've hit your usage limit."]]], code: 1).install()
        let r = try Codex().run(spec(), onSession: nil)
        XCTAssertTrue(r.throttled)
        XCTAssertEqual(r.resetsAt, weeklyReset)
        XCTAssertEqual(try Quota.throttledUntil("codex"), weeklyReset)
    }

    func testCodexUsageNotAllowedWithoutReachedType() throws {
        rl["ordinaryUsageAllowed"] = false
        XCTAssertTrue(try XCTUnwrap(Quota.readCodex())["throttled_until"].truthy)
        XCTAssertGreaterThan(try Quota.throttledUntil("codex"), now())
    }

    func testAuthFailureIsNotThrottle() throws {
        FakeStream([["type": "error", "message": "401 Unauthorized: please sign in"]], code: 1).install()
        let r = try Codex().run(spec(), onSession: nil)
        XCTAssertTrue(r.needsAuth)
        XCTAssertFalse(r.throttled)
    }
}

/// strictSchema keeps every model field and is accepted by both CLIs' strict modes.
final class SchemaTests: XCTestCase {
    func testEveryFieldSurvivesAndIsRequired() {
        XCTAssertEqual(Schemas.all.count, 21)
        for m in Schemas.all {
            let s = m.strictSchema(), names = Set(m.fields.map { $0.name })
            XCTAssertEqual(Set(s["properties"].obj.keys), names, m.name)
            XCTAssertEqual(Set(s["required"].strings), names, m.name)
            XCTAssertEqual(s["additionalProperties"], false, m.name)
        }
    }

    func testNestedTitleFieldsKept() {
        let s = Schemas.marketReport.strictSchema()
        XCTAssertFalse(s["properties"]["sources"]["items"]["properties"]["title"].isNull)
        XCTAssertFalse(Schemas.qaReport.strictSchema()["properties"]["findings"]["items"]["properties"]["title"].isNull)
        XCTAssertTrue(s["title"].isNull)                                          // no schema annotation named title
    }

    func testFilledSchemaValidatesForEveryModel() throws {
        for m in Schemas.all { _ = try m.validate(Providers.simFill(m.strictSchema())) }
        XCTAssertThrowsError(try Schemas.qaReport.validate(["verdict": "maybe"]))
    }

    func testTimeoutAppliesWhileAProviderIgnoresALargePrompt() throws {
        let start = now()                                         // > 64 KB pipe buffer, child never reads stdin
        let r = try Providers.stream(["/bin/sleep", "20"], stdin: String(repeating: "x", count: 300_000), cwd: NSTemporaryDirectory(),
                                     timeoutS: 1, workId: nil, onLine: { _ in })
        XCTAssertEqual(r.why, "timeout")
        XCTAssertLessThan(now() - start, 10)
    }
}

final class BugHuntStreamTests: Base {
    // A line handler that throws (a database error while ingesting a rate-limit event) left the agent CLI running.
    func testThrowingLineHandlerStopsTheChild() throws {
        let pidFile = Files.join(tmp, "pid")
        struct Boom: Error {}
        XCTAssertThrowsError(try Providers.stream(["/bin/sh", "-c", "echo $$ > \(pidFile); echo hi; sleep 30"], stdin: "", cwd: tmp,
                                                  timeoutS: 60, workId: nil) { _ in throw Boom() })
        let pid = Int32(Files.read(pidFile)?.trimmed ?? "") ?? 0
        XCTAssertGreaterThan(pid, 0)
        let end = now() + 5
        while kill(pid, 0) == 0, now() < end { usleep(50_000) }
        XCTAssertNotEqual(kill(pid, 0), 0, "the child is still running")
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
}

final class ProviderTranscriptContractTests: ContractBase {
    /// The full turn the adapter sends (argv, stdin, cwd, timeout) and what it makes of the stream.
    func record(_ backend: Provider, _ spec: RunSpec, _ lines: [JSON], code: Int32 = 0) throws -> JSON {
        var call: JSON = [:]
        let sessions = Locked<[String]>([])
        Providers.streamer = { args, stdin, cwd, timeout, _, onLine in
            call = ["args": J(args), "stdin": J(stdin), "cwd": J(cwd), "timeout_s": .double(timeout)]
            for l in lines { try onLine(l.dump()) }
            return (code, "", code == 0 ? "" : "stderr tail")
        }
        let r = try backend.run(spec) { sessions.v.append($0) }
        call["sessions"] = J(sessions.v)
        call["result"] = Golden.wire(r)
        return Golden.scrub(call, tmp: tmp)
    }

    /// A tool-using, schema-bound role turn, and a resumed cheap probe without MCP.
    func specs() -> (RunSpec, RunSpec) {
        var a = RunSpec(prompt: "Fix the crash on launch", cwd: "/tmp/demo")
        a.role = "engineer"; a.project = "demo"; a.node = "debug"; a.system = "You are the engineer."
        a.outSchema = ["type": "object", "properties": ["summary": ["type": "string"]], "required": ["summary"], "additionalProperties": false]
        a.tools = ["read", "write"]; a.mcpRole = "engineer"; a.name = "work-7 debug"
        var b = RunSpec(prompt: "Reply OK", cwd: "/tmp/demo")
        b.tier = "cheap"; b.resumeId = "R1"; b.persist = false; b.effort = "high"; b.tools = ["web"]; b.timeoutS = 90
        return (a, b)
    }

    func testBackendArgumentsAndParsedResults() throws {
        let (a, b) = specs()
        assertGolden("backend.claude", [try record(Claude(), a, Fixtures.claudeOK), try record(Claude(), b, Fixtures.claudeFail, code: 1)])
        assertGolden("backend.codex", [try record(Codex(), a, Fixtures.codexOK), try record(Codex(), b, Fixtures.codexFail, code: 1)])
        assertGolden("backend.gemini", [try record(Gemini(), a, Fixtures.geminiOK), try record(Gemini(), b, Fixtures.geminiFail, code: 1)])
    }
}
