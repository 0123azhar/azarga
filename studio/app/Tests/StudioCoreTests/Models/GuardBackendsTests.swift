// Characterization (FRAMEWORK.md step 00) of provider runs through Sim and Retrying, which move to SwilChainBackends (Retrying) and
// stay in StudioCore (Sim). Pins today's results, retry waits, token and cost totals and the kv `sim` script, so the move keeps them.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

/// Inner provider with a fixed list of results, one per call.
final class Script: @unchecked Sendable {
    var results: [RunResult]
    var calls = 0
    init(_ results: [RunResult]) { self.results = results }
}

struct ScriptedProvider: Provider {
    let name = "scripted"
    let script: Script
    func run(_ spec: RunSpec, onSession: ((String) -> Void)?) throws -> RunResult {
        defer { script.calls += 1 }
        onSession?("scripted-\(script.calls)")
        return script.results[min(script.calls, script.results.count - 1)]
    }
}

final class GuardBackendsTests: Base {
    var slept: [Double] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        addTeardownBlock { [previous = Providers.retrySleep] in Providers.retrySleep = previous }
        slept = []
        Providers.retrySleep = { [unowned self] in slept.append($0) }
    }

    func result(_ ok: Bool, _ error: String = "", usage: JSON = [:], cost: Double? = nil, duration: Double = 0) -> RunResult {
        var r = RunResult(ok: ok, provider: "scripted", model: "m")
        r.error = error
        r.usage = usage
        r.costUsd = cost
        r.durationS = duration
        return r
    }

    // ---------------------------------------------------------------- Sim

    func testSimRunFillsTheSchemaAndAppliesItsScript() throws {
        var s = RunSpec(prompt: "p", cwd: tmp)
        s.node = "build"
        s.outSchema = ["type": "object", "properties": ["summary": ["type": "string"], "passed": ["type": "boolean"], "n": ["type": "integer"],
                                                       "x": ["type": "number"], "files": ["type": "array", "items": ["type": "string"]],
                                                       "mode": ["enum": ["fast", "slow"]], "inner": ["type": "object", "properties": ["deep": ["type": "string"]]]]]
        try DB.kvSet("sim", ["claude": ["data": ["build": ["summary": "built it", "extra": 7]], "used_pct": 12]])
        let p = try Providers.get("claude")
        XCTAssertEqual(p.name, "claude")
        XCTAssertTrue(p is Retrying)                                    // every provider is wrapped in the retry layer
        let sessions = Locked<[String]>([])
        let r = try p.run(s) { sessions.v.append($0) }
        XCTAssertTrue(r.ok, r.error)
        XCTAssertEqual(r.provider, "claude")
        XCTAssertEqual(r.model, "sim")
        XCTAssertEqual(r.text, "simulated")
        XCTAssertEqual(r.data, ["summary": "built it", "passed": true, "n": 0, "x": 0, "files": [], "mode": "fast", "inner": ["deep": "simulated"], "extra": 7])
        XCTAssertEqual(r.usage, ["input": 100, "output": 50, "cached": 0])
        XCTAssertEqual(r.costUsd, 0)
        XCTAssertEqual(r.durationS, 0)
        XCTAssertEqual(r.retries, [])
        XCTAssertEqual(r.tools.map { $0["name"].s }, ["sim_tool"])
        XCTAssertFalse(r.throttled || r.needsAuth)
        XCTAssertEqual(r.error, "")
        XCTAssertEqual(sessions.v, [try XCTUnwrap(r.sessionId)])
        XCTAssertTrue(r.sessionId!.hasPrefix("sim-"))
        XCTAssertEqual(try Quota.latest("claude_sub")["five_hour"]?["used_pct"].dbl, 12)
        s.resumeId = "keep-me"
        XCTAssertEqual(try p.run(s, onSession: nil).sessionId, "keep-me")
        s.outSchema = nil
        XCTAssertNil(try p.run(s, onSession: nil).data)
        XCTAssertThrowsError(try Providers.get("nope")) { XCTAssertEqual("\($0)", "provider nope is not onboarded") }
    }

    func testSimWritesAFilePerNodeUnlessTheScriptSaysNothingChanged() throws {
        var s = RunSpec(prompt: "p", cwd: tmp)
        s.node = "build"
        s.tools = ["read", "write"]
        s.workId = try project()
        _ = try Providers.get("claude").run(s, onSession: nil)
        _ = try Providers.get("codex").run(s, onSession: nil)
        XCTAssertEqual(Files.read(Files.join(tmp, "docs/sim/build.md")), "- build by claude for work \(s.workId!)\n- build by codex for work \(s.workId!)\n")
        try DB.kvSet("sim", ["claude": ["data": ["debug": ["files_changed": []]]]])
        s.node = "debug"
        _ = try Providers.get("claude").run(s, onSession: nil)
        XCTAssertFalse(Files.exists(Files.join(tmp, "docs/sim/debug.md")))
        s.node = ""
        s.workId = nil
        s.tools = ["write"]
        _ = try Providers.get("claude").run(s, onSession: nil)
        XCTAssertEqual(Files.read(Files.join(tmp, "docs/sim/node.md")), "-  by claude for work None\n")      // an empty node keeps its slot
    }

    func testSimQaFillsAcceptanceChecksFromThePrompt() throws {
        var s = RunSpec(prompt: "Check it.\nACCEPTANCE CRITERIA (verified by the orchestrator):\n- AC1: The app opens\n- AC2: Timer counts down\n\nmore", cwd: tmp)
        s.node = "qa"
        s.outSchema = ["type": "object", "properties": ["acceptance_checks": ["type": "array"]]]
        let checks = try XCTUnwrap(Providers.get("claude").run(s, onSession: nil).data)["acceptance_checks"].arr
        XCTAssertEqual(checks.map { $0["criterion"].s }, [Proof.split("AC1: The app opens").1, Proof.split("AC2: Timer counts down").1])
        XCTAssertEqual(checks.first, ["criterion": J(Proof.split("AC1: The app opens").1), "method": "automated", "passed": true, "evidence": "simulated fresh check"])
    }

    func testSimThrottleAndScriptedFailures() throws {
        let until = now() + 600
        try DB.kvSet("sim", ["claude": ["throttle_until": .double(until)], "codex": ["fail_times": 2]])
        let t = try Providers.get("claude").run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertFalse(t.ok)
        XCTAssertTrue(t.throttled)
        XCTAssertEqual(t.resetsAt, until)
        XCTAssertEqual(t.error, "simulated usage limit")
        XCTAssertEqual(try DB.kvGet("throttle")["claude"]["until"].dbl, until, accuracy: 1)
        XCTAssertEqual(try Quota.latest("claude_sub")["five_hour"]?["used_pct"].dbl, 100)
        // a scripted failure is not transient: the retry layer returns it after one call, and the script counts down
        let f = try Providers.get("codex").run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertFalse(f.ok)
        XCTAssertEqual(f.error, "simulated provider failure")
        XCTAssertEqual(f.retries, [])
        XCTAssertEqual(try DB.kvGet("sim")["codex"]["fail_times"].int, 1)
        try DB.kvSet("sim", ["codex": ["fail_times": 1, "fail_msg": "custom failure"]])
        XCTAssertEqual(try Providers.get("codex").run(RunSpec(prompt: "p", cwd: tmp), onSession: nil).error, "custom failure")
        XCTAssertTrue(try Providers.get("codex").run(RunSpec(prompt: "p", cwd: tmp), onSession: nil).ok)
    }

    func testSimDelayHonoursCancellation() throws {
        let w = try project()
        try DB.workSet(w, ["state": "cancelled"])
        try DB.kvSet("sim", ["claude": ["delay_s": 5]])
        var s = RunSpec(prompt: "p", cwd: tmp)
        s.workId = w
        let t0 = now()
        XCTAssertThrowsError(try Providers.get("claude").run(s, onSession: nil)) { e in
            guard case StudioError.cancelled = e else { return XCTFail("\(e)") }
        }
        XCTAssertLessThan(now() - t0, 2)
    }

    // ---------------------------------------------------------------- Retrying

    // The wait/cost/classification matrix is SwilChain RetryingBackendTests; here: Studio's call_retry config, defaults, activity log,
    // cancellation through the work row, and the Providers.transient pass-through.
    func testRetryingTakesItsLimitsFromCallRetryConfig() throws {
        try Config.set("call_retry", ["attempts": 3, "base_s": 1.5, "max_s": 2])
        let script = Script([result(false, "API Error: socket hang up (ECONNRESET)", usage: ["input": 10, "cached": 0, "output": 5], cost: 0.01, duration: 1),
                             result(false, "503 service unavailable", usage: ["input": 20, "cached": 1, "output": 6], cost: 0.02, duration: 2),
                             result(false, "overloaded", duration: 0.5),
                             result(true, usage: ["input": 100, "cached": 0, "output": 50], cost: 0.1, duration: 3)])
        let r = try Retrying(ScriptedProvider(script: script)).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil)
        XCTAssertTrue(r.ok)
        XCTAssertEqual(script.calls, 4)                                                // attempts: 3 from config
        XCTAssertEqual(slept, [1, 0.5, 1, 1, 1, 1])                                    // waits 1.5, then 3 and 6 capped at 2, in 1 s slices
    }

    func testRetryingGivesUpAfterItsAttemptsAndLogsEachRetry() throws {
        let w = try project()
        var s = RunSpec(prompt: "p", cwd: tmp)
        s.workId = w
        let script = Script([result(false, "fetch failed")])
        let r = try Retrying(ScriptedProvider(script: script)).run(s, onSession: nil)  // defaults: 2 attempts, 5 s then 10 s
        XCTAssertFalse(r.ok)
        XCTAssertEqual(script.calls, 3)
        XCTAssertEqual(r.error, "fetch failed")
        XCTAssertEqual(r.retries, ["fetch failed", "fetch failed"])
        XCTAssertEqual(slept.reduce(0, +), 15)
        XCTAssertEqual(slept.count, 15)
        let log = Activity.tail(w)
        XCTAssertTrue(log.contains("↻ scripted glitch (fetch failed); retry 1/2 in 5s"), log)
        XCTAssertTrue(log.contains("↻ scripted glitch (fetch failed); retry 2/2 in 10s"), log)
    }

    func testRetryingWithNoAttemptsInConfigReturnsTheFirstResult() throws {
        try Config.set("call_retry", ["attempts": 0])
        let script = Script([result(false, "ECONNRESET")])
        XCTAssertEqual(try Retrying(ScriptedProvider(script: script)).run(RunSpec(prompt: "p", cwd: tmp), onSession: nil).error, "ECONNRESET")
        XCTAssertEqual(script.calls, 1)
    }

    func testRetryingStopsWaitingWhenTheWorkIsCancelled() throws {
        let w = try project()
        try DB.workSet(w, ["state": "cancelled"])
        var s = RunSpec(prompt: "p", cwd: tmp)
        s.workId = w
        let script = Script([result(false, "ECONNRESET")])
        XCTAssertThrowsError(try Retrying(ScriptedProvider(script: script)).run(s, onSession: nil)) { e in
            guard case StudioError.cancelled = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(script.calls, 1)
        XCTAssertEqual(slept, [])
    }

    func testTransientIsTheFrameworkClassifier() {
        XCTAssertTrue(Providers.transient(result(false, "ECONNRESET")))
        XCTAssertFalse(Providers.transient(result(false, "timeout")))
    }
}
