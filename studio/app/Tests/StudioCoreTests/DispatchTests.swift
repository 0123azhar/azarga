// Experts dispatch: provider switching, quota waits and scope reverts.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class DispatchTests: Base {
    var repo = "", w = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        repo = try gitRepo()
        w = try project(workdir: repo)
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 10)
    }

    func testSwitchOnThrottleThenReuse() throws {
        try fresh("codex_sub", 40)                                            // claude has more headroom: routed first
        try DB.kvSet("sim", ["claude": ["throttle_until": .double(now() + 600)], "codex": ["used_pct": 40]])
        let (data, r) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertEqual(r["provider"].s, "codex")
        XCTAssertEqual(data["summary"].s, "simulated")
        let states = try DB.q("SELECT provider, state FROM steps WHERE work_id=? ORDER BY id", w).map { "\($0["provider"].s):\($0["state"].s)" }
        XCTAssertEqual(states, ["claude:throttled", "codex:done"])
        let (_, r2) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertTrue(r2["reused"].truthy)
    }

    func testFailingProviderSwitchesAndIsAudited() throws {
        try fresh("codex_sub", 40)
        Config.set("call_retry.attempts", 0)
        try DB.kvSet("sim", ["claude": ["fail_times": 1, "fail_msg": "boom"], "codex": ["used_pct": 40]])
        let (_, r) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertEqual(r["provider"].s, "codex")
        let ev = try XCTUnwrap(DB.one("SELECT data FROM audit WHERE event='provider.switched'"))
        XCTAssertTrue(ev["data"].s.contains("\"from\":\"claude\""), ev["data"].s)
    }

    func testPaidInvalidAnswerExhaustsBudgetBeforeTierRetry() throws {
        Config.set("work_token_budget", 150)
        let invalid: JSON = ["data": ["plan": ["summary": []]]]
        try DB.kvSet("sim", ["claude": invalid, "codex": invalid])

        func dispatch() throws -> JSON {
            try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R).1
        }
        XCTAssertThrowsError(try dispatch()) { error in
            guard case StudioError.blocked(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("Spent 150 of 150"), reason)
        }
        XCTAssertEqual(try DB.q("SELECT state FROM steps WHERE work_id=? ORDER BY id", w).map { $0["state"].s }, ["failed"])

        try DB.kvSet("sim", [:])
        Config.set("work_token_budget", 300)
        _ = try dispatch()
        XCTAssertTrue(try dispatch()["reused"].truthy)
        XCTAssertEqual(try DB.q("SELECT state FROM steps WHERE work_id=? ORDER BY id", w).map { $0["state"].s }, ["failed", "done"])
    }

    func testWaitForQuotaWhenAllThrottled() throws {
        let until = now() + 600
        try DB.kvSet("sim", ["claude": ["throttle_until": .double(until)], "codex": ["throttle_until": .double(until)]])
        XCTAssertThrowsError(try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R)) { e in
            guard case StudioError.waitForQuota(let u, _) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(u, until, accuracy: 1)
        }
    }

    func testScopeViolationReverted() throws {
        try DB.kvSet("sim", [:])
        let (_, r) = try Experts.dispatch(w, "research", "research", "Research", "go", Base.R)     // writes docs/research/** only
        XCTAssertEqual(r["scope_violations"].strings, ["docs/sim/research.md"])
        XCTAssertFalse(Files.exists(Files.join(repo, "docs/sim/research.md")))
        XCTAssertEqual(Git.changed(repo), [])
        XCTAssertNotNil(try DB.one("SELECT 1 FROM audit WHERE event='agent.scope_violation'"))
    }

    func testGlobScope() {
        XCTAssertEqual(Git.outOfScope(["App/a.swift", "App/x/b.swift", "README.md", "Tests/t.swift"], ["App/**", "Tests/*"]), ["README.md"])
    }
}
