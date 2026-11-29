// Characterization (FRAMEWORK.md step 00) of the workflow run loop before it moves to SwilChainGraph (StateGraph) and its `wf`
// checkpoint to SwilChainStore (SQLiteCheckpointer): what is saved when, how a run resumes, which suspension saves first, the step and
// root spans, the route check and unknown-step texts, and reopen/rerun. Uses its own step table, so no agent or repo is involved.
import Foundation
import XCTest
@testable import StudioCore

final class GuardGraphTests: Base {
    var w = 0
    var ran: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        addTeardownBlock { [nodes = Workflow.nodes, routes = Workflow.routes] in
            Workflow.nodes = nodes
            Workflow.routes = routes
        }
        ran = []
        w = try project()
        try DB.x("UPDATE work SET kind='fix', payload=? WHERE id=?", (["start": "t_a"] as JSON).dump(), w)   // entry: the owner's start step
    }

    func checkpoint() throws -> (next: String, state: JSON)? {
        try DB.one("SELECT next, state FROM wf WHERE work_id=?", w).map { ($0["next"].s, JSON.parse($0["state"].s) ?? .null) }
    }
    func spans() throws -> [String] {
        try DB.q("SELECT kind, name, ok, error, ended FROM spans WHERE work_id=? ORDER BY id", w).map {
            "\($0["kind"].s):\($0["name"].s):\($0["ended"].isNull ? "open" : $0["ok"].int == 1 ? "ok" : "fail")\($0["error"].s.isEmpty ? "" : ":" + $0["error"].s)"
        }
    }
    func steps(_ table: [String: Workflow.Node]) {
        Workflow.nodes = [:]
        for (name, node) in table { Workflow.nodes[name] = { [unowned self] s in ran.append(name); return try node(&s) } }
    }

    func testFreshRunSavesBeforeTheFirstStepAndAfterEveryStep() throws {
        let seen = Locked<[JSON]>([])
        steps(["t_a": { [unowned self] s in seen.v.append(try XCTUnwrap(checkpoint()).state); s["a"] = 1; return "t_b" },
               "t_b": { [unowned self] s in
                   let c = try XCTUnwrap(checkpoint())
                   XCTAssertEqual(c.next, "t_b")
                   seen.v.append(c.state)
                   s["b"] = 2
                   return nil }])
        let out = try Workflow.run(w)
        XCTAssertEqual(seen.v, [["work_id": .int(w), "project": "demo"], ["work_id": .int(w), "project": "demo", "a": 1]])
        XCTAssertEqual(out, ["work_id": .int(w), "project": "demo", "a": 1, "b": 2])
        XCTAssertEqual(try checkpoint()?.next, "")                                      // "" = finished
        XCTAssertEqual(try checkpoint()?.state, out)
        XCTAssertEqual(try spans(), ["work:t:ok", "step:t_a:ok", "step:t_b:ok"])
        XCTAssertEqual(try Workflow.run(w), out)                                      // a finished run returns its state and runs nothing
        XCTAssertEqual(ran, ["t_a", "t_b"])
    }

    func testAFailedStepResumesThereWithTheStateBeforeIt() throws {
        let calls = Locked(0)
        steps(["t_a": { s in s["a"] = 1; return "t_b" },
               "t_b": { s in calls.v += 1; s["partial"] = true; if calls.v == 1 { throw StudioError.runtime("power cut") }; return nil }])
        XCTAssertThrowsError(try Workflow.run(w)) { XCTAssertEqual("\($0)", "power cut") }
        let c = try XCTUnwrap(checkpoint())
        XCTAssertEqual(c.next, "t_b")
        XCTAssertEqual(c.state, ["work_id": .int(w), "project": "demo", "a": 1])       // the failed step's edits are not kept
        XCTAssertEqual(try spans(), ["work:t:fail:power cut", "step:t_a:ok", "step:t_b:fail:power cut"])
        let out = try Workflow.run(w)                                                  // resume order and edit rollback: SwilChain AgentsFrameworkTests
        XCTAssertEqual(out["partial"], true)
        XCTAssertEqual(try spans(), ["work:t:fail:power cut", "step:t_a:ok", "step:t_b:fail:power cut", "work:t:ok", "step:t_b:ok"])   // a retry opens a new root
    }

    func testOnlyAnApprovalWaitSavesTheStepsEditsBeforeStopping() throws {
        let calls = Locked(0), tries = Locked(0)
        steps(["t_a": { s in s["a"] = 1; return "t_b" },
               "t_b": { s in calls.v += 1; s["asked"] = .int(calls.v); if calls.v == 1 { throw StudioError.awaitingApproval("apr-1") }; return "t_c" },
               "t_c": { s in tries.v += 1; s["c_try"] = .int(tries.v); if tries.v == 1 { throw StudioError.waitForQuota(until: 1, reason: "codex inside reserve") }; return nil }])
        XCTAssertThrowsError(try Workflow.run(w)) { e in guard case StudioError.awaitingApproval("apr-1") = e else { return XCTFail("\(e)") } }
        XCTAssertEqual(try checkpoint()?.next, "t_b")
        XCTAssertEqual(try checkpoint()?.state["asked"], 1)                              // saved with the step's edits
        XCTAssertEqual(try spans(), ["work:t:open", "step:t_a:ok", "step:t_b:ok:waiting: waiting for owner approval apr-1"])
        XCTAssertThrowsError(try Workflow.run(w)) { e in guard case StudioError.waitForQuota = e else { return XCTFail("\(e)") } }
        XCTAssertEqual(try checkpoint()?.next, "t_c")
        XCTAssertEqual(try checkpoint()?.state["c_try"], .null)                          // other waits rethrow without a save
        XCTAssertEqual(try checkpoint()?.state["asked"], 2)
        XCTAssertEqual(try Workflow.run(w)["c_try"], 2)                                  // so the step starts again from the saved state
        XCTAssertEqual(ran, ["t_a", "t_b", "t_b", "t_c", "t_c"])
        XCTAssertEqual(try spans().filter { $0.hasPrefix("work:") }, ["work:t:ok"])       // one root across the waits, closed at the end
    }

    func testRouteCheckAndUnknownStepTexts() throws {
        steps(["t_a": { _ in "t_b" }, "t_b": { _ in nil }])
        Workflow.routes["t_a"] = ["t_c"]
        XCTAssertThrowsError(try Workflow.run(w)) { XCTAssertEqual("\($0)", "workflow route check: step t_a may not go to t_b") }
        XCTAssertEqual(try checkpoint()?.next, "t_a")
        Workflow.routes["t_a"] = ["t_b"]
        Workflow.routes["t_b"] = ["t_a"]
        XCTAssertThrowsError(try Workflow.run(w)) { XCTAssertEqual("\($0)", "workflow route check: step t_b may not go to finish") }
        try DB.x("UPDATE wf SET next='t_zz' WHERE work_id=?", w)
        XCTAssertThrowsError(try Workflow.run(w)) { XCTAssertEqual("\($0)", "unknown workflow step t_zz") }
    }

    func testBlockedRunEndsFinishedAndReopenOrRerunMovesIt() throws {
        steps(["t_a": { s in s["blocked"] = "plug in the iPad"; s["debug_round"] = 1; return nil }, "t_b": { _ in nil }])
        XCTAssertThrowsError(try Workflow.run(w)) { e in guard case StudioError.blocked("plug in the iPad") = e else { return XCTFail("\(e)") } }
        XCTAssertEqual(try checkpoint()?.next, "")
        XCTAssertEqual(try spans(), ["work:t:fail:plug in the iPad", "step:t_a:ok"])
        XCTAssertThrowsError(try Workflow.run(w))                                        // the finished checkpoint reports the same block
        XCTAssertEqual(ran, ["t_a"])
        XCTAssertTrue(try Workflow.reopen(w))
        var c = try XCTUnwrap(checkpoint())
        XCTAssertEqual(c.next, "verify")
        XCTAssertEqual(c.state["blocked"], .null)
        XCTAssertEqual(c.state["debug_round"], 2)
        XCTAssertEqual(c.state["reopened"], true)
        XCTAssertFalse(try Workflow.reopen(w))                                           // only a finished, blocked run reopens
        for (block, next) in [("QA findings: 2 open", "qa"), ("verification needed: owner check", "acceptance_gate")] {
            try Workflow.save(w, "", ["work_id": .int(w), "project": "demo", "blocked": J(block)])
            XCTAssertTrue(try Workflow.reopen(w))
            XCTAssertEqual(try checkpoint()?.next, next)
        }
        try Workflow.rerun(w, from: "t_b")
        c = try XCTUnwrap(checkpoint())
        XCTAssertEqual(c.next, "t_b")
        XCTAssertEqual(c.state["debug_round"], 2)
        XCTAssertEqual(c.state["reopened"], true)
        try DB.x("DELETE FROM wf WHERE work_id=?", w)
        try Workflow.rerun(w, from: "t_a")
        XCTAssertEqual(try checkpoint()?.state, ["work_id": .int(w), "project": "demo"])
        XCTAssertThrowsError(try Workflow.rerun(999_999, from: "t_a")) { XCTAssertEqual("\($0)", "unknown work 999999") }
    }
}
