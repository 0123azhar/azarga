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
        try Config.set("call_retry.attempts", 0)
        try DB.kvSet("sim", ["claude": ["fail_times": 1, "fail_msg": "boom"], "codex": ["used_pct": 40]])
        let (_, r) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertEqual(r["provider"].s, "codex")
        let ev = try XCTUnwrap(DB.one("SELECT data FROM audit WHERE event='provider.switched'"))
        XCTAssertTrue(ev["data"].s.contains("\"from\":\"claude\""), ev["data"].s)
    }

    /// A step that a restart had cut off went on with its old provider, although the owner had chosen another one since then, or only the part
    /// of its quota was left that is kept for the owner.
    func testACutOffStepGoesOnOnlyWhereItStillMayRun() throws {
        var round = 0
        func goOn() throws -> (provider: String, session: String, old: String) {
            round += 1
            let id = try DB.x("INSERT INTO steps(work_id,project,node,role,provider,model,effort,state,started,key,session_id) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                              w, "demo", "plan", "product_planning", "codex", "m", "", "running", now(), "plan:\(round)", "held").lastRowId
            let (_, r) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, attempt: round, write: ["docs/**"])
            return (r["provider"].s, r["session"]["id"].s, try DB.one("SELECT state FROM steps WHERE id=?", id)!["state"].s)
        }
        try fresh("codex_sub", 40)                                            // claude has more room: a new step would go there
        XCTAssertTrue(try goOn() == ("codex", "held", "done"))
        try DB.workSet(w, ["payload": #"{"provider":"claude"}"#])
        let chosen = try goOn()
        XCTAssertEqual([chosen.provider, chosen.old], ["claude", "cancelled"])
        try DB.workSet(w, ["payload": "{}"])
        try fresh("codex_sub", 97)
        let reserve = try goOn()
        XCTAssertEqual([reserve.provider, reserve.old], ["claude", "cancelled"])
        XCTAssertNotEqual(reserve.session, "held")
    }

    /// Codex needed a new sign-in and Claude was out of quota for days: the item only said that it waits for quota.
    func testAMissingSignInIsNamedBeforeTheQuota() throws {
        let bin = Files.join(tmp, "codex")
        try Files.write(bin, "#!/bin/sh\necho '{\"type\":\"error\",\"message\":\"unexpected status 401 Unauthorized\"}'\nexit 1\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin)
        try Config.set("notify.channels", ["sim"])
        try Config.set("providers.codex.sim", false)
        try Config.set("providers.codex.bin", J(bin))
        let reset = now() + 5 * 86400
        try Quota.markThrottled("claude", reset, "weekly limit")
        for _ in 0..<2 {                                                      // each usage refresh lets the item try again
            XCTAssertThrowsError(try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R)) { e in
                guard case StudioError.waitForQuota(let until, let why) = e else { return XCTFail("\(e)") }
                XCTAssertEqual(until, reset, accuracy: 1)
                XCTAssertTrue(why.hasPrefix("codex needs you to sign in again (in the app or CLI); claude: "), why)
                XCTAssertFalse(why.contains("already tried"), why)
            }
        }
        XCTAssertEqual(try DB.kvGet("sim_outbox").arr.map { $0["subject"].s }, ["Sign in again: codex"], "told once")
        try Config.set("providers.claude.enabled", false)                         // nobody whose quota could come back
        XCTAssertThrowsError(try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R)) { e in
            guard case StudioError.blocked(let why) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(why, "codex needs you to sign in again (in the app or CLI)")
        }
    }

    func testPaidInvalidAnswerExhaustsBudgetBeforeTierRetry() throws {
        try Config.set("work_token_budget", 150)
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
        try Config.set("work_token_budget", 300)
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
