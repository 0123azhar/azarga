// Port of tests/test_workflow.py: the workflow end to end with the Sim provider, plus command checks for non-Xcode projects.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class WorkflowTests: WorkflowBase {
    func testProductPipelinePrepareOnly() throws {
        let w = try Projects.enqueue(slug, "product", "Pomodoro timer", payload: ["idea": "a focus timer"])
        let out = try Workflow.run(w)
        let st = try steps(w)
        XCTAssertEqual(Set(st.keys), ["research:0:0", "research:1:0", "decide:0", "plan:0", "build:0", "qa:0", "package:0"])
        XCTAssertNotEqual(st["decide:0"], st["research:0:0"])                         // second expert on another provider
        XCTAssertNotEqual(st["qa:0"], st["build:0"])                                  // QA independent of the builder
        XCTAssertEqual(out["decision"]["status"].s, "accepted")
        XCTAssertEqual(out["approval"]["state"].s, "not-requested")
        XCTAssertTrue(out["release"].isNull)
        let d = try XCTUnwrap(DB.one("SELECT * FROM decisions WHERE work_id=?", w))
        XCTAssertTrue(Files.exists(Files.join(p["workdir"].s, d["path"].s)))
        let log = Sh.run(["git", "-C", p["workdir"].s, "log", "--format=%s%n%b"]).out
        XCTAssertTrue(log.contains("Studio-Work: \(w)"))
        XCTAssertTrue(log.contains("Studio-Provider: "))
        XCTAssertTrue(Files.exists(Files.join(p["workdir"].s, "store/listing.json")))
        let r = try XCTUnwrap(DB.one("SELECT second_of, outcome FROM routing WHERE node='decide'"))
        XCTAssertFalse(r["second_of"].isNull)
        XCTAssertEqual(r["outcome"].s, "verified")
        XCTAssertEqual(try Workflow.run(w)["decision"], out["decision"])              // finished: no new work
        XCTAssertEqual(try steps(w).count, 7)
        // tracing: work root → step spans → agent spans (tokens, provider) → tool spans
        let sp = try DB.q("SELECT * FROM spans WHERE work_id=? ORDER BY id", w)
        let root = try XCTUnwrap(sp.first { $0["kind"].s == "work" })
        XCTAssertTrue(root["ok"].truthy)
        XCTAssertEqual(sp.filter { $0["kind"].s == "agent" }.count, 7)
        let ag = try XCTUnwrap(sp.first { $0["kind"].s == "agent" })
        XCTAssertEqual(ag["input"].int, 100)
        XCTAssertFalse(ag["provider"].s.isEmpty)
        XCTAssertEqual(sp.first { $0["id"].int == ag["parent"].int }?["kind"].s, "step")
        XCTAssertTrue(sp.contains { $0["kind"].s == "tool" && $0["parent"].int == ag["id"].int })
        XCTAssertTrue(try Spans.tree(w).first?.hasPrefix("work ") ?? false)
        let rs = try Spans.stats(days: 1)
        XCTAssertEqual(rs["agent_calls"].int, 7)
        XCTAssertEqual(rs["input"].int, 700)
        XCTAssertGreaterThanOrEqual(rs["step_runs"].int, 7)
        XCTAssertEqual(rs["failure_rate"].dbl, 0)
        XCTAssertEqual(rs["steps"].arr.reduce(0) { $0 + $1["input"].int }, 700)
    }

    /// The second opinion advised against building the idea. The app page said "finished", and the suggestions asked for a QA pass.
    func testAnIdeaThatTheReviewRejectsIsNotShownAsBuilt() throws {
        let no: JSON = ["data": ["decide": ["recommendation": "stop"]]]
        try DB.kvSet("sim", ["claude": no, "codex": no])
        let w = try Projects.enqueue(slug, "product", "Pomodoro timer", payload: ["idea": "a focus timer"])
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(Set(try steps(w).keys), ["research:0:0", "research:1:0", "decide:0"])
        let why = "not built, because the review of its research advised against it (docs/decisions/work-\(w).md)"
        XCTAssertEqual(try XCTUnwrap(DB.work(w))["last_result"].s, why)
        let line = try AppState.apps()[0]["now"].s
        XCTAssertTrue(line.hasSuffix("is finished: \(why)."), line)
        XCTAssertEqual(try AppState.lifecycle(slug, "ios")["phase"].s, "idea")
        // the owner has it built all the same
        XCTAssertTrue(AppState.runStep(w, "plan")["ok"].truthy)
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(try XCTUnwrap(DB.work(w))["last_result"].s, "done")
        XCTAssertNotEqual(try AppState.lifecycle(slug, "ios")["phase"].s, "idea")
    }

    func testTokenBudgetBlocksFurtherSteps() throws {
        try Config.set("work_token_budget", 100)                 // the Sim spends 150 fresh tokens per step
        try DB.kvSet("sim_checks", ["fail", "pass", "pass"])
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        XCTAssertThrowsError(try Workflow.run(w)) { e in     // the block names the open problem and the spend, not only the cap
            for s in ["token budget: stopped before debug round 1", "Still open: sim: fail", "Spent 150 of 100", "build 150"] {
                XCTAssertTrue("\(e)".contains(s), "\(e)")
            }
        }
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND tokens != '{}'", w), 1)
        try Config.set("work_token_budget", 0)                   // no cap: the same item now finishes
        XCTAssertNoThrow(try Workflow.run(w))
    }

    func testWorkBudgetFromOwnerToolOverridesDefault() throws {
        try Config.set("work_token_budget", 0)                   // default: no cap; the owner caps this one item
        try DB.kvSet("sim_checks", ["fail", "pass", "pass"])
        let w = try Projects.enqueue(slug, "fix", "Fix crash"), owner = OwnerMCP()
        XCTAssertTrue(owner.call("set_token_limit", ["work": .int(w), "value": 100]).hasPrefix("OK: work #\(w) budget 100"))
        XCTAssertThrowsError(try Workflow.run(w)) { e in XCTAssertTrue("\(e)".contains("Spent 150 of 100"), "\(e)") }
        XCTAssertTrue(owner.call("set_token_limit", ["work": .int(w), "value": -1]).hasPrefix("OK"))   // back to the default
        XCTAssertNoThrow(try Workflow.run(w))
        XCTAssertTrue(owner.call("set_token_limit", ["key": "debug_rounds", "value": 99]).hasPrefix("FAIL"))   // out of range
        XCTAssertTrue(owner.call("set_token_limit", ["key": "work_token_budget", "value": 500000]).contains("work_token_budget = 500000"))
        XCTAssertEqual(Config.get("work_token_budget").int, 500000)
    }

    func testTokenBudgetForecastsRepeatRounds() throws {
        try Config.set("work_token_budget", 400)                 // build 150 + debug 150 fit; a second 150 debug round would not
        try DB.kvSet("sim_checks", .array(Array(repeating: "fail", count: 6)))
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        XCTAssertThrowsError(try Workflow.run(w)) { e in
            XCTAssertTrue("\(e)".contains("stopped before debug round 2"), "\(e)")
            XCTAssertTrue("\(e)".contains("estimated at ~150"), "\(e)")
        }
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND tokens != '{}'", w), 2)
    }

    func testTokenBudgetStillRunsQAOnPaidWork() throws {
        try Config.set("work_token_budget", 100)                 // build overspends, but its passing work still gets its QA verdict
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        XCTAssertNoThrow(try Workflow.run(w))
        XCTAssertNotNil(try steps(w)["qa:0"])
    }

    func testFixWithoutEstablishedRootCauseIsNotCommitted() throws {
        let bad: JSON = ["used_pct": 10, "data": ["build": ["diagnosis": "not-established", "root_cause": ""]]]
        try DB.kvSet("sim", ["claude": bad, "codex": bad])
        let before = Git.head(p["workdir"].s), w = try Projects.enqueue(slug, "fix", "Fix intermittent crash")
        assertBlocked(w)
        XCTAssertEqual(Git.head(p["workdir"].s), before)
        XCTAssertTrue(Git.changed(p["workdir"].s).isEmpty)
        XCTAssertTrue(try DB.one("SELECT state FROM steps WHERE work_id=? AND key='build:0'", w)?["state"].s == "blocked")
    }

    func testDeviceSensitiveFixWaitsForObservedBehaviorThenFinishesWithoutAnotherAgent() throws {
        let w = try Projects.enqueue(slug, "fix", "Alarm did not ring on time",
                                     payload: ["instructions": "Fix AlarmKit scheduling", "acceptance": ["A system alarm rings at the set time on an iPhone"]])
        assertBlocked(w)
        let before = try count("SELECT COUNT(*) n FROM steps WHERE work_id=?", w)
        let state = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s))
        XCTAssertTrue(state["blocked"].s.hasPrefix("verification needed:"), state.dump())
        XCTAssertEqual(state["verification"]["status"].s, "human-needed")
        XCTAssertEqual(state["verification"]["checks"].strings, ["A system alarm rings at the set time on an iPhone"])
        XCTAssertTrue((try DB.work(w)?["next_action"].s ?? "").contains("A system alarm rings at the set time on an iPhone"))
        try Workflow.ownerVerification(w, passed: true, actor: "test")
        let out = try Workflow.run(w)
        XCTAssertEqual(out["verification"]["status"].s, "passed")
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=?", w), before)
        XCTAssertEqual(try DB.one("SELECT kind FROM evidence WHERE work_id=? AND result='pass' ORDER BY id DESC", w)?["kind"].s, "owner-observed")
    }

    func testFailedOwnerDeviceCheckReturnsToDebugAndAsksAgain() throws {
        let w = try Projects.enqueue(slug, "fix", "System alarm never goes off")
        assertBlocked(w)
        try Workflow.ownerVerification(w, passed: false, actor: "test")
        assertBlocked(w)
        XCTAssertNotNil(try steps(w)["debug:1"])
        let state = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s))
        XCTAssertTrue(state["blocked"].s.hasPrefix("verification needed:"), state.dump())
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='owner-observed' AND result='fail'", w), 1)
        let detail = try XCTUnwrap(JSON.parse(try DB.one("SELECT detail FROM evidence WHERE work_id=? AND kind='owner-observed' AND result='fail' ORDER BY id DESC", w)!["detail"].s))
        XCTAssertTrue(detail["owner_note"].s.contains("System alarm never goes off"))
    }

    func testBoundedDebugLoop() throws {
        // Each debug round now has a pre-commit full-suite gate, so round one
        // consumes an additional check before the normal verify checkpoint.
        try DB.kvSet("sim_checks", ["fail", "fail", "fail", "pass"])
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        let out = try Workflow.run(w)
        XCTAssertEqual(out["debug_round"].int, 2)
        XCTAssertNotNil(try steps(w)["debug:2"])
        let log = Git.run(p["workdir"].s, "log", "--format=%s")
        XCTAssertFalse(log.contains("fix: debug round 1 for work \(w)"))
        XCTAssertTrue(log.contains("fix: debug round 2 for work \(w)"))
        // the verified fix became one lesson that later prompts can retrieve
        let docs = try DB.q("SELECT id FROM rag_docs WHERE kind='lesson'")
        XCTAssertEqual(docs.count, 1)
        let text = try DB.q("SELECT text FROM rag_fts WHERE kind='lesson'")[0]["text"].s
        XCTAssertTrue(Lessons.forPrompt(slug, text).hasPrefix("LESSONS FROM EARLIER RUNS"))
        XCTAssertEqual(Lessons.forPrompt(slug, "zzzunrelated"), "")
    }

    func testRepairRoutesAreLabeledByTheCandidateThatActuallyPassed() throws {
        try DB.kvSet("sim_checks", ["fail", "pass"])
        let w = try Projects.enqueue(slug, "fix", "Fix a failing check")
        _ = try Workflow.run(w)
        let rows = try DB.q("SELECT node, outcome FROM routing WHERE work_id=? AND node IN ('build','debug') ORDER BY id", w)
        XCTAssertEqual(rows.map { "\($0["node"].s):\($0["outcome"].s)" }, ["build:rejected", "debug:verified"])
    }

    /// Pilot app #29: after each repair both suites ran twice on the same commit, a minute each time.
    func testChecksThatPassedOnARepairAreNotRepeatedOnTheSameCode() throws {
        try DB.kvSet("sim_checks", ["fail", "pass", "unused"])
        let w = try Projects.enqueue(slug, "fix", "Fix a failing check")
        let out = try Workflow.run(w)
        XCTAssertEqual(try DB.kvGet("sim_checks"), ["unused"])
        XCTAssertTrue(Activity.tail(w).contains("not repeated"), Activity.tail(w))
        let row = try XCTUnwrap(try DB.q("SELECT result, commit_sha FROM evidence WHERE work_id=? AND kind='simulated' ORDER BY id", w).last)
        XCTAssertEqual(row["result"].s, "pass")
        XCTAssertEqual(row["commit_sha"].s, out["candidate_sha"].s, "what passed is proof for the commit of the repair")
        XCTAssertTrue(out["checked_sha"].isNull, "for one time only: whoever asks for the checks later gets them")
    }

    func testDebugGivesUpWithFailureRecord() throws {
        try DB.kvSet("sim_checks", .array(Array(repeating: "fail", count: 10)))
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        assertBlocked(w)
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM failures WHERE work_id=?", w), 1)
        XCTAssertEqual(try steps(w).keys.filter { $0.hasPrefix("debug") }.count, Config.get("debug_rounds").int)
        // the owner sees how far the run got: rounds against the limit and what still fails
        let prog = AppState.progress(try DB.work(w)!)
        XCTAssertTrue(prog.contains("fix round 3 of 3") && prog.contains("debug ×3") && prog.contains("still failing: sim"), prog)
        XCTAssertEqual(AppState.progress(["id": 9999]), "")
        assertBlocked(w)                                                              // stays blocked, no new agent runs
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM failures WHERE work_id=?", w), 1)
        // the owner fixed it and chose "try again": one fresh check runs and the work can finish
        try DB.kvSet("sim_checks", ["pass"])
        try Workflow.reopen(w)
        XCTAssertFalse(try Workflow.run(w)["blocked"].truthy)
    }

    func testResumeAfterCrashReusesFinishedNodes() throws {
        let w = try Projects.enqueue(slug, "feature", "Settings screen")
        let orig = Workflow.nodes["build"]!
        let calls = Locked(0)
        Workflow.nodes["build"] = { s in
            calls.v += 1
            if calls.v == 1 { throw StudioError.runtime("power cut") }
            return try orig(&s)
        }
        defer { Workflow.nodes["build"] = orig }
        XCTAssertThrowsError(try Workflow.run(w))
        let nPlan = try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND node='plan'", w)
        try Workflow.run(w)
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND node='plan'", w), nPlan)
        XCTAssertEqual(calls.v, 2)
    }

    func testRouteCheckStopsAWrongPath() throws {
        let w = try Projects.enqueue(slug, "feature", "Settings screen")
        let orig = Workflow.nodes["build"]!
        Workflow.nodes["build"] = { _ in "release" }                                  // build may only go to verify
        defer { Workflow.nodes["build"] = orig }
        XCTAssertThrowsError(try Workflow.run(w)) { XCTAssertTrue("\($0)".contains("route check")) }
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND node='package'", w), 0)
        // a hard failure ends the attempt's root span instead of leaving it "running"
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM spans WHERE work_id=? AND kind='work' AND ended IS NULL", w), 0)
    }

    func testWaitIsNotAFailureOrRetry() throws {
        let w = try Projects.enqueue(slug, "feature", "Pause me")
        let orig = Workflow.nodes["build"]!
        Workflow.nodes["build"] = { _ in throw StudioError.paused }
        XCTAssertThrowsError(try Workflow.run(w))
        Workflow.nodes["build"] = orig
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM spans WHERE work_id=? AND kind='work' AND ended IS NULL", w), 1)   // kept for resume
        _ = try? Workflow.run(w)
        let build = try Spans.stats(days: 1)["steps"].arr.first { $0["step"].s == "build" }
        XCTAssertEqual(build?["failures"].int, 0)
        XCTAssertEqual(build?["retries"].int, 0)
        XCTAssertTrue(try Spans.tree(w).contains { $0.contains("⏸ paused") })
    }

    func testResearchTopicsRunInParallelAndResumeOnlyUnfinished() throws {
        let w = try Projects.enqueue(slug, "product", "Habit app", payload: ["topics": ["a", "b", "c"]])
        let orig = Workflow.nodes["decide"]!
        Workflow.nodes["decide"] = { _ in throw StudioError.runtime("stop after research") }
        XCTAssertThrowsError(try Workflow.run(w))
        Workflow.nodes["decide"] = orig
        let n = try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND node LIKE 'research:%'", w)
        XCTAssertEqual(n, 3)
        let st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].str))
        XCTAssertEqual(st["research"].arr.map { $0["topic"].s }, ["a", "b", "c"])     // kept in topic order
        _ = try? Workflow.run(w)
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND node LIKE 'research:%'", w), 3)
    }

    func testReleaseWaitsForApprovalThenUploadsOnce() throws {
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", "{\"release\": {\"mode\": \"submit\"}}", slug)
        let w = try Projects.enqueue(slug, "release", "Ship 1.0", payload: ["version": "1.0", "build": "3"])
        let aid = awaitApproval(w)
        _ = awaitApproval(w)                                                          // still pending: no duplicate request
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM approvals"), 1)
        _ = try Approvals.respond(try approvalCode(), "approve", NSUserName())
        let out = try Workflow.run(w)
        XCTAssertEqual(out["release"]["id"].s, "sim-upload-3")
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s, "used")
        XCTAssertEqual(try DB.one("SELECT state FROM external_actions")?["state"].s, "done")
    }

    func testConnectedAppleAccountStillUsesDryRun() throws {
        try Config.set("workflow.release_service", "")
        let key = Files.join(tmp, "AuthKey_DEFERRED.p8")
        try Files.write(key, "not used while upload is deferred")
        try Config.set("apple.asc", ["key_id": "DEFERRED", "issuer_id": "issuer", "key_path": J(key)])
        try Config.set("apple.team_id", "TEAM123456")
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", "{\"release\": {\"mode\": \"submit\"}}", slug)
        let w = try Projects.enqueue(slug, "release", "Dry-run 1.0", payload: ["version": "1.0", "build": "4"])
        _ = awaitApproval(w)
        _ = try Approvals.respond(try approvalCode(), "approve", NSUserName())
        let out = try Workflow.run(w)
        XCTAssertTrue(out["release"]["dry_run"].truthy)
        XCTAssertEqual(try DB.one("SELECT kind FROM evidence WHERE check_name='release.upload'")?["kind"].s, "dry-run")
    }

    func testDeniedReleaseEndsWithoutUpload() throws {
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", "{\"release\": {\"mode\": \"submit\"}}", slug)
        let w = try Projects.enqueue(slug, "release", "Ship 1.0")
        _ = awaitApproval(w)
        _ = try Approvals.respond(try approvalCode(), "deny", NSUserName())
        let out = try Workflow.run(w)
        XCTAssertEqual(out["approval"]["state"].s, "denied")
        XCTAssertNil(try DB.one("SELECT * FROM external_actions"))
    }

    func testQaOnlyItem() throws {
        let w = try Projects.enqueue(slug, "qa", "Re-run QA")
        let out = try Workflow.run(w)
        XCTAssertTrue(out["qa"]["passed"].truthy)
        XCTAssertEqual(Set(try steps(w).keys), ["qa:0"])
    }

    /// Work 17: failing checks used all three debug rounds, then QA raised a fixable finding and the run blocked without one
    /// fix attempt. QA findings now have their own rounds, and "try again" gives them a fresh set.
    func testQaFindingsGetFixRoundsAfterChecksUsedTheDebugRounds() throws {
        let max = Config.get("debug_rounds").int
        try DB.kvSet("sim_checks", ["fail", "fail", "fail", "fail", "fail", "pass"])  // rounds 1-3 go to failing checks
        let fail: JSON = ["qa": ["verdict": "fail"], "debug": ["files_changed": ["A.swift"], "fix_summary": "fixed"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": fail], "codex": ["used_pct": 30, "data": fail]])
        let w = try Projects.enqueue(slug, "fix", "Fix composer")
        assertBlocked(w)
        func state() throws -> JSON { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].str)! }
        XCTAssertEqual(try state()["qa_fix_round"].int, max)
        XCTAssertEqual(try state()["debug_round"].int, max * 2)
        XCTAssertTrue(try state()["blocked"].s.hasPrefix("QA findings need the owner"))
        XCTAssertTrue(AppState.progress(try DB.work(w)!).contains("QA fix round \(max) of \(max)"))
        // "try again" without a hand fix: QA still fails, so the studio fixes it itself instead of blocking at once
        try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
        try Workflow.reopen(w)
        XCTAssertEqual(try state()["qa_fix_round"].int, 0)
        XCTAssertFalse(try Workflow.run(w)["blocked"].truthy)
    }

    /// Work 22 was paused after it blocked; resuming it must start a fresh check, not report the old block again.
    func testResumingAWorkItemPausedAfterItBlockedReopensIt() throws {
        let fail: JSON = ["qa": ["verdict": "fail"], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": fail], "codex": ["used_pct": 30, "data": fail]])
        let w = try Projects.enqueue(slug, "fix", "Fix alarm")
        assertBlocked(w)
        _ = try Projects.setWorkState(w, "pause")
        XCTAssertEqual(try Projects.setWorkState(w, "resume"), "queued")
        let row = try XCTUnwrap(try DB.one("SELECT next, state FROM wf WHERE work_id=?", w))
        XCTAssertEqual(row["next"].s, "qa")
        XCTAssertTrue(JSON.parse(row["state"].s)?["reopened"].truthy ?? false)
    }

    /// Work #7: every debug round continued one session whose context kept growing. New QA findings start a fresh session;
    /// another round on the same findings continues it.
    func testNewQaFindingsDebugInAFreshSession() throws {
        let fail: JSON = ["qa": ["verdict": "fail", "findings": [["severity": "P1", "title": "Alarm never fires", "detail": "d", "file": "A.swift"]]],
                          "debug": ["files_changed": ["A.swift"], "fix_summary": "fixed"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": fail], "codex": ["used_pct": 30, "data": fail]])
        let w = try Projects.enqueue(slug, "fix", "Fix alarm")
        assertBlocked(w)
        var sid: [String: String] = [:]
        for r in try DB.q("SELECT key, session_id FROM steps WHERE work_id=? AND state='done'", w) { sid[r["key"].s] = r["session_id"].s }
        XCTAssertNotEqual(sid["debug:1"], sid["build:0"])                         // new findings: fresh session
        XCTAssertNil(sid["debug:2"], "the same QA findings after a fix round go to the owner, not another debug round")
        XCTAssertTrue(Activity.tail(w).contains("fresh session"))
    }

    /// Work 22: QA found the real cause (a repeating notification an earlier build left on the phone) but rated it P2, so it never
    /// reached a fix round; the rounds went to "no real-device proof", which no code change can fix. A defect that could cause
    /// the reported problem now blocks a fix whatever its severity, and proof gaps go to the proof gate instead of debugging.
    func testQaFindingThatExplainsTheReportIsFixedWhateverItsSeverity() throws {
        func run(_ findings: JSON, verdict: String = "fail") throws -> (steps: [String: String], state: JSON) {
            let data: JSON = ["qa": ["verdict": J(verdict), "findings": findings], "debug": ["files_changed": ["A.swift"], "fix_summary": "fixed"]]
            try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
            let w = try Projects.enqueue(slug, "fix", "Alarm shows a notification instead of ringing")
            _ = try? Workflow.run(w)
            return (try steps(w), JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null)
        }
        let cause: JSON = ["severity": "P2", "title": "Legacy notification never cleared", "detail": "d", "file": "A.swift", "kind": "defect", "explains_report": true]
        XCTAssertNotNil(try run([cause]).steps["debug:1"])
        var minor = cause; minor["explains_report"] = false
        XCTAssertTrue(try run([minor]).state["qa"]["findings"].arr.isEmpty)       // a minor defect alone does not block
        let gap: JSON = ["severity": "P1", "title": "No real-device proof", "detail": "d", "file": "", "kind": "proof-gap", "explains_report": false]
        let gapRun = try run([gap])
        XCTAssertNil(gapRun.steps["debug:1"])
        XCTAssertTrue(gapRun.state["qa"]["passed"].truthy, gapRun.state["qa"].dump())    // on to the proof gate
        XCTAssertEqual(gapRun.state["qa"]["proof_gaps"].arr.count, 1)
        // answers saved before the fields existed still validate: a finding without them is a defect that does not explain the report
        let old = try Schemas.finding.validate(["severity": "P1", "title": "t", "detail": "d", "file": ""])
        XCTAssertEqual(old["kind"].s, "defect")
        XCTAssertFalse(old["explains_report"].truthy)
    }

    /// Pilot app #29: a re-check wrote "Sound row overlaps: fixed by this diff" among its findings, and the next repair began.
    func testAFindingThatIsFixedIsNotOpen() throws {
        let fixed: JSON = ["severity": "P1", "title": "The sound row overlaps", "detail": "gone", "file": "A.swift", "kind": "fixed", "explains_report": true]
        let r = try fixRun("Editor overlaps", qa: ["verdict": "fail", "findings": [fixed]], debug: ["files_changed": ["A.swift"], "fix_summary": "fixed"])
        XCTAssertFalse(r.keys.contains("debug:1"), "\(r.keys)")
        XCTAssertEqual(r.state["qa"]["findings"], [])
        XCTAssertTrue(Workflow.recheckPrompt(["findings": [fixed]], since: "abc", acc: []).contains("kind: fixed"))
    }

    /// A fix whose simulated QA and debug answers are `qa` and `debug`, run once: its model steps in order and its saved run state.
    func fixRun(_ title: String, qa: JSON, debug: JSON, payload: JSON = [:]) throws -> (w: Int, keys: [String], state: JSON) {
        let data: JSON = ["qa": qa, "debug": debug]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, "fix", title, payload: payload)
        _ = try? Workflow.run(w)
        return (w, try stepKeys(w), try runState(w))
    }
    func stepKeys(_ w: Int) throws -> [String] { try DB.q("SELECT key FROM steps WHERE work_id=? ORDER BY id", w).map { $0["key"].s } }
    func runState(_ w: Int) throws -> JSON { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null }

    /// The two proof-gap shapes: QA names the gap as a finding, or QA files no finding and the gap is an unpassed acceptance check.
    enum ProofGap {
        static let explicitFinding: JSON = [
            "verdict": "fail",
            "findings": [["severity": "P1", "title": "Alarm ringing needs a real-device run", "detail": "d", "file": "", "kind": "proof-gap", "explains_report": false]],
            "acceptance_checks": [["criterion": "Alarm rings at the set time", "method": "simulator", "passed": false, "evidence": "needs a phone"]]]
        static let ac1 = "A unit test shows that launching with the alarm off removes a pending \"sample.alarm\" request"
        static let ac2 = "Launching with the alarm on still schedules only the AlarmKit alarm, with no legacy notification"
        static let fixCriteria = ["Establish the root cause with reproduction or concrete evidence before claiming the fix.",
                                  "Prove the reported behavior works; do not merely hide an error, swallow a failure, or substitute a weaker fallback."]
        static let inferredFromChecks: JSON = [
            "verdict": "fail", "findings": [],
            "acceptance_checks": [["criterion": J("AC1: \(ac1)"), "method": "automated", "passed": true, "evidence": "LaunchCleanupTests passes"],
                                  ["criterion": J("AC2: \(ac2)"), "method": "simulator", "passed": false, "evidence": "needs AlarmKit on a phone"],
                                  ["criterion": J("AC3: \(fixCriteria[0])"), "method": "artifact", "passed": true, "evidence": "git show e38d322"],
                                  ["criterion": J("AC4: \(fixCriteria[1])"), "method": "automated", "passed": true, "evidence": "regression test"]]]
    }

    /// Work 22 sequence: QA said "code is correct, only real-device/owner evidence missing" (verdict fail, every finding a proof
    /// gap, acceptance checks unpassed for lack of a device) and the studio then ran QA 17x, debug 10x, verify 11x. Now the first
    /// such QA is binding: no model step after it, straight to "verification needed:" with the owner checklist; QA on the same
    /// candidate is never re-run, and a debug round with no diff is neither counted nor repeated.
    func testProofGapOnlyQaGoesStraightToOwnerWithNoMoreModelSteps() throws {
        let run = try fixRun("Alarm shows a notification instead of ringing", qa: ProofGap.explicitFinding,
                             debug: ["files_changed": [], "fix_summary": "no change"])
        let qa = try XCTUnwrap(run.keys.firstIndex { $0.hasPrefix("qa") }, run.keys.joined(separator: ","))
        XCTAssertEqual(Array(run.keys[(qa + 1)...]), [], "model steps after the first proof-gap QA: \(run.keys)")
        XCTAssertTrue(run.state["blocked"].s.hasPrefix("verification needed:"), run.state["blocked"].s)
        XCTAssertEqual(run.state["verification"]["status"].s, "human-needed")
        XCTAssertEqual(run.state["debug_round"].int, 0)
        // the same candidate reaching QA again reuses the verdict instead of another QA run
        var again = run.state; again["blocked"] = .null
        try Workflow.save(run.w, "qa", again)
        _ = try? Workflow.run(run.w)
        XCTAssertEqual(try stepKeys(run.w), run.keys)
    }

    /// Pilot app #28: QA said that only a run on a device was missing. A tablet was connected, and the owner was asked to do it. A probe in that
    /// run shows the behaviour; that the app starts does not.
    func testAMissingDeviceRunIsMadeBeforeTheOwnerIsAsked() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let found = "Bluetooth headphones are found.", checks: [JSON] = [["criterion": J(found), "method": "real-device", "passed": false, "evidence": "needs a device"]]
            + ProofGap.fixCriteria.enumerated().map { i, text in ["criterion": J("AC\(i + 2): \(text)"), "method": "automated", "passed": true, "evidence": "seen"] }
        var qa = ProofGap.explicitFinding.obj; qa["acceptance_checks"] = .array(checks)
        func run(_ title: String, _ result: JSON) throws -> (w: Int, keys: [String], state: JSON, asked: String) {
            try DB.kvSet("sim_device_run", [result])
            let r = try fixRun(title, qa: .object(qa), debug: ["files_changed": [], "fix_summary": "no change"], payload: ["acceptance": [J(found)]])
            return (r.w, r.keys, r.state, try XCTUnwrap(DB.work(r.w))["next_action"].s)
        }
        let starts = try run("Export button is grey", ["result": "pass"])
        XCTAssertEqual(starts.state["device_run"]["result"].s, "pass")
        XCTAssertEqual(starts.state["verification"]["missing"].strings, ["AC1 (physical device)"])
        XCTAssertTrue(starts.asked.contains("it stayed up; only a person can confirm this"), starts.asked)
        let away = try run("Search finds nothing", ["result": "blocked", "blocker": "the tablet is locked"])
        XCTAssertTrue(away.asked.contains("the tablet is locked"), away.asked)
        for r in [starts, away] { XCTAssertEqual(r.keys.filter { $0.hasPrefix("debug") || $0.hasPrefix("audit") }, [], "no model step") }
        let shown = try run("Menu closes too early", ["result": "pass", "probes": [["id": try ofNextItem("AC1"), "pass": true, "detail": "one device found"]]])
        XCTAssertEqual(shown.state["verification"]["status"].s, "passed", shown.state.dump())
        XCTAssertTrue(shown.keys.contains { $0.hasPrefix("audit") }, "a probe is the agent's own proof: another one looks at it")
    }

    func testADeviceThatWentAwayIsNoDefectButAHangIs() {
        let killed = "hung: no output for 600 s", away: [JSON] = [["udid": "T1", "available": false], ["udid": "P2", "available": true]]
        func why(_ hung: String?, _ errors: [String], now devices: [JSON]) -> String { Apple.stalled(hung, errors, on: "Tablet", udid: "T1") { devices } }
        XCTAssertTrue(why(killed, [], now: away).hasPrefix("Tablet stopped answering"))
        XCTAssertEqual(why(killed, [], now: [["udid": "T1", "available": true]]), "", "the app or a test hangs")
        XCTAssertEqual(why(killed, ["testExport failed"], now: away), "", "it failed before")
        XCTAssertEqual(why(nil, [], now: away), "", "it was not killed")
        XCTAssertEqual(why(killed, [], now: []), "", "nobody can tell")
    }

    /// Work 23 replay: QA said "the fix is correct" but marked the AlarmKit criterion simulator/not passed and the discipline
    /// criterion owner/not passed; the studio then ran build→qa→debug×4 (14× the 40k small-fix target). Now it stops after the
    /// first QA (plus the free device step) and asks the owner.
    func testWork23ProofGapLoopStopsAfterFirstQA() throws {
        let run = try fixRun("Legacy alarm notification fires after launch", qa: ProofGap.inferredFromChecks,
                             debug: ["files_changed": ["App/Alarm.swift"], "fix_summary": "", "root_cause": "none"],
                             payload: ["acceptance": [J(ProofGap.ac1), J(ProofGap.ac2)]])
        let qa = try XCTUnwrap(run.keys.firstIndex { $0.hasPrefix("qa") }, run.keys.joined(separator: ","))
        XCTAssertEqual(Array(run.keys[(qa + 1)...]).filter { !$0.hasPrefix("device") }, [], "no model step after the first QA: \(run.keys)")
        XCTAssertFalse(run.keys.contains { $0.hasPrefix("debug") || $0.hasPrefix("audit") }, run.keys.joined(separator: ","))
        XCTAssertEqual(run.state["verification"]["status"].s, "human-needed", run.state.dump())
        XCTAssertTrue(run.state["blocked"].s.hasPrefix("verification needed:"), run.state["blocked"].s)
        XCTAssertTrue(run.state["verification"]["missing"].strings.contains { $0.hasPrefix("AC2") }, run.state["verification"].dump())
        XCTAssertEqual(run.state["debug_round"].int, 0)
    }

    /// A QA round that repeats the previous round's findings after a fix does not start another debug round.
    func testRepeatedQaFindingsGoToOwnerNotDebug() throws {
        let bug: JSON = ["severity": "P1", "title": "Stale snooze request survives launch", "detail": "d", "file": "App/W.swift", "kind": "defect", "explains_report": true]
        let data: JSON = ["qa": ["verdict": "fail", "findings": [bug], "acceptance_checks": []],
                          "debug": ["files_changed": ["App/W.swift"], "fix_summary": "removed snooze too", "root_cause": "snooze id not cleared"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, "fix", "Snooze rings after launch")
        _ = try? Workflow.run(w)
        let keys = try DB.q("SELECT key FROM steps WHERE work_id=? ORDER BY id", w).map { $0["key"].s }
        XCTAssertEqual(keys.filter { $0.hasPrefix("debug") }.count, 1, keys.joined(separator: ","))
        XCTAssertEqual(keys.filter { $0.hasPrefix("qa") }.count, 2, keys.joined(separator: ","))
    }

    /// Work 23 step 105: QA reviewed beyond its diff and failed the item for it. An out-of-scope finding never fails the item;
    /// it becomes a follow-up that suggest_work offers until a work item takes its title.
    func testOutOfScopeQaFindingBecomesFollowUpNotFailure() throws {
        let other: JSON = ["severity": "P1", "title": "Settings screen leaks a timer", "detail": "unrelated to this change", "file": "App/Settings.swift",
                           "kind": "defect", "explains_report": false, "scope": "out-of-scope"]
        let data: JSON = ["qa": ["verdict": "fail", "findings": [other], "acceptance_checks": []], "debug": ["files_changed": ["A.swift"], "fix_summary": "fixed"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, "fix", "Snooze rings after launch")
        _ = try? Workflow.run(w)
        XCTAssertNil(try steps(w)["debug:1"])
        let st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null
        XCTAssertTrue(st["qa"]["passed"].truthy, st["qa"].dump())
        XCTAssertEqual(st["qa"]["follow_ups"].arr.count, 1)
        let titles = { try AppState.suggestions(self.slug, "").map { $0["title"].s } }
        let listed = try titles()
        XCTAssertTrue(listed.contains("Follow-up: Settings screen leaks a timer"), listed.joined(separator: " | "))
        _ = try Projects.enqueue(slug, "fix", "Follow-up: Settings screen leaks a timer")
        XCTAssertFalse(try titles().contains("Follow-up: Settings screen leaks a timer"), "queued once: no longer suggested")
        // an out-of-scope label cannot hide a defect that explains the reported problem
        var cause = other; cause["explains_report"] = true
        let d2: JSON = ["qa": ["verdict": "fail", "findings": [cause], "acceptance_checks": []], "debug": ["files_changed": ["A.swift"], "fix_summary": "fixed"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": d2], "codex": ["used_pct": 30, "data": d2]])
        let w2 = try Projects.enqueue(slug, "fix", "Alarm silent")
        _ = try? Workflow.run(w2)
        XCTAssertNotNil(try steps(w2)["debug:1"])
    }

    /// After two QA runs with the candidate's automated proof complete, QA is not run again: the proof gate takes over.
    func testQaRoundCapWhenAutomatedProofIsComplete() throws {
        let bug: JSON = ["severity": "P1", "title": "Stale snooze request survives launch", "detail": "d", "file": "App/W.swift", "kind": "defect", "explains_report": true]
        let crit = "Saving the snooze length persists it"
        let data: JSON = ["qa": ["verdict": "fail", "findings": [bug],
                                 "acceptance_checks": [["criterion": J(crit), "method": "automated", "passed": true, "evidence": "SnoozeTests passes"]]],
                          "debug": ["files_changed": ["App/W.swift"], "fix_summary": "removed snooze too", "root_cause": "snooze id not cleared"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, "feature", "Snooze length setting", payload: ["acceptance": [J(crit)]])
        _ = try? Workflow.run(w)
        func qaSteps() throws -> Int { try DB.q("SELECT key FROM steps WHERE work_id=? AND node='qa'", w).count }
        let ran = try qaSteps()
        var st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null
        XCTAssertEqual(st["qa_runs"].int, 2, st.dump())
        XCTAssertTrue(st["qa"]["recheck"].truthy, "the second QA is a diff-only re-check")
        // QA passed; then the proof gate failed it (device run) and a debug round made a new candidate, which reaches QA a third time
        st["blocked"] = .null; st["qa"]["commit"] = "an-older-commit"; st["qa"]["passed"] = false; st["proof_failure"] = "device"
        try Workflow.save(w, "qa", st)
        _ = try? Workflow.run(w)
        XCTAssertEqual(try qaSteps(), ran, "no third QA run")
        st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null
        XCTAssertTrue(st["qa"]["capped"].truthy, st["qa"].dump())
        XCTAssertTrue(Activity.tail(w).contains("no further QA round"))
        // automated proof incomplete: QA runs again
        st["blocked"] = .null; st["qa"]["commit"] = "an-older-commit"; st["qa"]["passed"] = true; st["proof_failure"] = .null
        st["qa"]["acceptance_checks"] = [["criterion": J(crit), "method": "automated", "passed": false, "evidence": "fails"]]
        try Workflow.save(w, "qa", st)
        _ = try? Workflow.run(w)
        XCTAssertEqual(try qaSteps(), ran + 1)
        // QA's own last verdict was a failure with open defects: not complete, QA runs again
        st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null
        st["blocked"] = .null; st["qa"]["commit"] = "an-older-commit"; st["qa"]["passed"] = false; st["proof_failure"] = .null
        st["debug_round"] = .int(st["debug_round"].int + 1)                     // the next candidate comes from a new debug round
        st["qa"]["acceptance_checks"] = [["criterion": J(crit), "method": "automated", "passed": true, "evidence": "ok"]]
        try Workflow.save(w, "qa", st)
        _ = try? Workflow.run(w)
        XCTAssertEqual(try qaSteps(), ran + 2)
    }

    /// Work #24 was a copy of blocked #23 made by "run this step": it lost #23's history. Now the step reruns on the item itself.
    func testRunStepRerunsOnTheSameItemKeepingHistory() throws {
        let fail: JSON = ["qa": ["verdict": "fail"], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": fail], "codex": ["used_pct": 30, "data": fail]])
        let w = try Projects.enqueue(slug, "fix", "Fix alarm")
        assertBlocked(w)
        let before = try count("SELECT COUNT(*) n FROM work"), round = (JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null)["debug_round"].int
        XCTAssertTrue(AppState.runStep(w, "qa")["ok"].truthy)
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM work"), before, "no copy")
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        let row = try XCTUnwrap(try DB.one("SELECT next, state FROM wf WHERE work_id=?", w))
        let st = JSON.parse(row["state"].s) ?? .null
        XCTAssertEqual(row["next"].s, "qa")
        XCTAssertTrue(st["blocked"].isNull)
        XCTAssertFalse(st["build"].isNull, "earlier steps' results are kept")
        XCTAssertEqual(st["debug_round"].int, round + 1)
        try DB.workSet(w, ["state": "running"])
        XCTAssertFalse(AppState.runStep(w, "qa")["ok"].truthy, "a running item is not changed")
        XCTAssertFalse(AppState.runStep(w, "nonsense")["ok"].truthy)
    }

    /// Pilot app #28 was linked to five items by an earlier rule, and kept their criteria for good. What it does repeat stays, also when the
    /// earlier item is open again.
    func testAStepThatRunsAgainDropsTheLinksThatNoLongerHold() throws {
        let real = try Projects.enqueue(slug, "fix", "The recorded note is lost"), other = try Projects.enqueue(slug, "feature", "Dark colours")
        let w = try Projects.enqueue(slug, "fix", "Recorded note is lost again")
        /// Runs `step` again on an item with these links that QA has passed or not: its links, whether QA's verdict stands, and where it starts.
        func again(_ links: [Int], passed: Bool = true, from step: String = "verify", asked: Bool = true) throws -> (links: [Int], stands: Bool, next: String) {
            try Workflow.save(w, "acceptance_gate", ["work_id": .int(w), "project": J(slug), "repeat_of": .array(links.map { ["id": .int($0)] }),
                                                     "qa": ["commit": "abc", "passed": .bool(passed)]])
            try Workflow.rerun(w, from: step, asked: asked)
            let row = try XCTUnwrap(try DB.one("SELECT next, state FROM wf WHERE work_id=?", w)), st = JSON.parse(row["state"].str) ?? [:]
            return (st["repeat_of"].arr.map { $0["id"].int }, st["qa"]["commit"].s == "abc", row["next"].s)
        }
        XCTAssertEqual(try again([real, other], asked: false).links, [real, other], "the studio's own way back changes nothing")
        XCTAssertEqual(try again([real]).links, [real])
        XCTAssertTrue(try again([real]).stands, "the same code and the same criteria")
        let fewer = try again([real, other], from: "device")
        XCTAssertEqual(fewer.links, [real])
        XCTAssertFalse(fewer.stands, "the criterion that names the earlier fixes reads differently")
        XCTAssertEqual(fewer.next, "qa", "nothing after QA can judge it")
        let none = try again([other], from: "device")
        XCTAssertEqual(none.links, [])
        XCTAssertTrue(try none.next == "device" && again([other]).stands, "what is left is what QA has passed")
        XCTAssertFalse(try again([other], passed: false).stands, "it may have failed only a criterion that is gone")
    }

    // The request was about the earlier result. An owner who approved it afterwards released a build that nobody had asked them about.
    func testAStepThatRunsAgainWithdrawsTheRequestForTheEarlierResult() throws {
        for (step, state) in [("build", "expired"), ("release", "approved")] {
            let w = try Projects.enqueue(slug, "release", "Ship it"), id = try Approvals.request(slug, "upload", ["n": .int(w)], workId: w, summary: "Upload").0
            try DB.x("UPDATE approvals SET state='approved' WHERE id=?", id)
            try Workflow.save(w, "gate", ["work_id": .int(w), "project": J(slug), "gate_approval": J(id), "approval": ["id": J(id), "state": "approved"]])
            XCTAssertTrue(AppState.runStep(w, step)["ok"].truthy)
            XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", id)?["state"].s, state, step)
            let st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str) ?? [:]
            XCTAssertEqual([st["gate_approval"].s, st["approval"]["id"].s], step == "release" ? [id, id] : ["", ""], step)
        }
    }

    // Paused, but its run was still ending: the run then wrote its own checkpoint over the chosen step.
    func testAStepIsNotChosenWhileTheRunOfAPausedItemIsStillEnding() throws {
        let w = try Projects.enqueue(slug, "feature", "Add stats"), s = Scheduler(maxParallel: 1)
        try Workflow.save(w, "verify", ["work_id": .int(w), "project": J(slug)])
        try DB.workSet(w, ["state": "paused"])
        try s.lock()
        defer { s.unlock() }
        XCTAssertTrue(try DB.leaseAcquire("repo:\(slug)", "work:\(w)"))
        let r = AppState.runStep(w, "build")
        XCTAssertFalse(r["ok"].truthy)
        XCTAssertTrue(r["message"].s.contains("still finishing its step"), r["message"].s)
        XCTAssertEqual(try DB.one("SELECT next FROM wf WHERE work_id=?", w)?["next"].s, "verify")
        try DB.leaseRelease("repo:\(slug)", "work:\(w)")
        XCTAssertTrue(AppState.runStep(w, "build")["ok"].truthy)
    }

    /// How often an agent really ran for each of these steps.
    private func agentRuns(_ w: Int, _ nodes: String...) throws -> [Int] {
        try nodes.map { try count("SELECT COUNT(*) n FROM audit WHERE event='agent.start' AND work_id=? AND json_extract(data,'$.node')=?", w, $0) }
    }

    /// The window offers "Run this step" for every step that an item skipped, so a step can start without what an earlier one makes. Deciding
    /// without research crashed the scheduler, and so did every later start of it.
    func testAStepWithoutItsInputStartsWithTheStepThatMakesIt() throws {
        let w = try Projects.enqueue(slug, "feature", "Add stats")
        try Workflow.run(w)
        XCTAssertTrue(AppState.runStep(w, "decide")["ok"].truthy)
        XCTAssertEqual(try Workflow.run(w)["decision"]["status"].s, "accepted")
        XCTAssertEqual(try agentRuns(w, "research:0", "decide", "plan", "build", "qa"), [1, 1, 1, 2, 2])
        for step in ["gate", "release"] {
            let f = try Projects.enqueue(slug, "feature", "Skipped \(step)")
            try Workflow.run(f)
            XCTAssertTrue(AppState.runStep(f, step)["ok"].truthy)
            XCTAssertEqual(try Workflow.run(f)["approval"]["state"].s, "not-requested", step)
            XCTAssertEqual(try agentRuns(f, "package", "build"), [1, 1], step)
        }
    }

    /// The steps after the chosen one took over the results of the earlier run: the item ended as proven, although nobody had built the new
    /// plan and QA had not looked at it.
    func testRunStepDoesThatStepAndTheOnesAfterItAgain() throws {
        let w = try Projects.enqueue(slug, "feature", "Add stats", payload: ["plan": true])
        try Workflow.run(w)
        XCTAssertEqual(try agentRuns(w, "plan", "build", "qa"), [1, 1, 1])
        for (n, step) in ["plan", "build"].enumerated() {
            XCTAssertTrue(AppState.runStep(w, step)["ok"].truthy)
            try Workflow.run(w)
            XCTAssertEqual(try agentRuns(w, "plan", "build", "qa"), [2, n + 2, n + 2], step)
        }
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM steps WHERE work_id=? AND state='done'", w), 8, "the earlier runs stay in the history")
    }

    /// A debug step that reports no fix summary did not fix anything.
    func testDebugWithEmptySummaryCountsAsFailed() throws {
        let bug: JSON = ["severity": "P1", "title": "Stale request", "detail": "d", "file": "App/W.swift", "kind": "defect", "explains_report": true]
        let data: JSON = ["qa": ["verdict": "fail", "findings": [bug], "acceptance_checks": []],
                          "debug": ["files_changed": ["App/W.swift"], "fix_summary": " ", "root_cause": ""]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, "fix", "Snooze rings after launch")
        _ = try? Workflow.run(w)
        let keys = try DB.q("SELECT key FROM steps WHERE work_id=? ORDER BY id", w).map { $0["key"].s }
        XCTAssertEqual(keys.filter { $0.hasPrefix("debug") }.count, 1, keys.joined(separator: ","))
        XCTAssertEqual(keys.filter { $0.hasPrefix("qa") }.count, 1, "no QA after a failed debug: \(keys)")
        let st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s) ?? .null
        XCTAssertEqual(st["repair"]["outcome"].s, "empty-summary", st["repair"].dump())
    }

    /// A debug round that changed nothing fixed nothing: its conclusion must not become a lesson (work 22 saved "no code defect").
    func testDebugRoundThatChangedNothingSavesNoLesson() {
        var s: JSON = ["work_id": 1, "qa": ["passed": false]]
        Lessons.pending(&s, [["title": "No real-device proof"]], ["root_cause": "no defect found", "fix_summary": "nothing"], changed: false)
        XCTAssertTrue(s["lesson_pending"].isNull)
        Lessons.pending(&s, [["title": "Alarm never fires"]], ["root_cause": "id reused", "fix_summary": "own id"], changed: true)
        XCTAssertEqual(s["lesson_pending"]["cause"].s, "id reused")
    }

    func testQaFailWithoutCodeChangeGoesToOwnerAndPackage() throws {
        let fail: JSON = ["qa": ["verdict": "fail"], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": fail], "codex": ["used_pct": 30, "data": fail]])
        let w = try Projects.enqueue(slug, "product", "Ship with open QA")
        let out = try Workflow.run(w)                                                 // prepare-only policy: ends after gate
        XCTAssertEqual(out["debug_round"].int, 0)                                     // a no-diff round is not a round, and not repeated
        XCTAssertFalse(out["package"].isNull)
        let w2 = try Projects.enqueue(slug, "qa", "QA only")
        assertBlocked(w2)
        // the package run went on, so only this message tells the owner; the other item stopped, and "Blocked: needs you" says so at once
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM notifications WHERE subject='QA findings need you'"), 1)
    }
}

/// Non-Xcode projects: owner-defined command checks, policy write scope, provider allowlist, software specialist.
final class CommandChecksTests: GitEnvBase {
    var p: JSON = .null

    override func setUpWithError() throws {
        try super.setUpWithError()
        p = try Projects.new("Tool Kit", platforms: ["python"], parent: tmp, scaffold: false)
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 5)
        XCTAssertEqual(try Projects.enqueue(p["slug"].s, "fix", "Fix the export"), 1)     // the item that the checks here run for
    }

    func policy(_ pol: JSON) throws -> JSON {
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", pol.dump(), p["slug"])
        return try DB.project(p["slug"].s)!
    }

    func testRunChecksUsesPolicyCommandsAndRecordsEvidence() throws {
        let good: JSON = ["name": "good", "cmd": ["/bin/sh", "-c", "echo fine"]]
        let q = try policy(["checks": [good, ["name": "bad", "cmd": ["/bin/sh", "-c", "echo boom; exit 3"]]]])
        let res = try Workflow.runChecks(1, q)
        XCTAssertFalse(res["ok"].truthy)
        XCTAssertEqual(res["results"].arr.map { "\($0["target"].s):\($0["result"].s)" }, ["good:pass", "bad:fail"])
        XCTAssertEqual(res["results"][1]["errors"].strings, ["boom"])
        let ev = try DB.q("SELECT kind, check_name, result FROM evidence WHERE project=? ORDER BY id", q["slug"])
        XCTAssertEqual(ev.map { "\($0["kind"].s):\($0["check_name"].s):\($0["result"].s)" }, ["command:good:pass", "command:bad:fail"])
        XCTAssertTrue(try Workflow.runChecks(1, policy(["checks": [good]]))["ok"].truthy)
    }

    func testHungCheckSaysHungAndKeepsItsLastOutput() throws {
        let q = try policy(["checks": [["name": "slow", "cmd": ["/bin/sh", "-c", "echo running testAlarm; sleep 30"], "timeout": 1]]])
        let r = try Workflow.runChecks(1, q)["results"][0]
        XCTAssertEqual(r["result"].s, "fail")
        XCTAssertTrue(r["summary"].s.hasPrefix("hung: no exit after 1 s"), r["summary"].s)
        XCTAssertTrue(r["summary"].s.contains("running testAlarm"), r["summary"].s)
    }

    func testXcodeWatchReportsProgressAndKillsAStall() throws {
        try Config.set("xcode_stall_s", 1)
        let log = Files.join(tmp, "x.log")
        let sh = "echo \"Test Case '-[A testOk]' passed (0.1 seconds).\"; echo \"Test Case '-[A testAlarm]' failed (0.2 seconds).\"; sleep 30"
        let (r, hung) = XcodeWatch.run(["/bin/sh", "-c", sh], cwd: tmp, workId: 1, label: "Xcode test macos", log: log)
        XCTAssertEqual(r.code, 124)
        XCTAssertTrue(hung?.hasPrefix("hung: Xcode test macos no output for 1 s") == true, hung ?? "nil")
        XCTAssertTrue(hung?.contains("testAlarm") == true, hung ?? "nil")
        XCTAssertTrue(Files.read(log)?.contains("testOk") == true)                 // the log fills while it runs
        let a = Activity.tail(1)
        for s in ["▶︎ Xcode test macos started", "✗ Test Case '-[A testAlarm]' failed", "1 passed, 1 failed", "⚠︎ hung"] { XCTAssertTrue(a.contains(s), a) }
        try Config.set("xcode_stall_s", 0)                                             // off: a quick run just finishes
        let (ok, none) = XcodeWatch.run(["/bin/sh", "-c", "echo done"], cwd: tmp, workId: nil, label: "x", log: log)
        XCTAssertTrue(ok.ok && none == nil && ok.text == "done\n")
    }

    func testMissingBinaryIsAFailedCheckNotACrash() throws {
        let q = try policy(["checks": [["name": "gone", "cmd": ["/nonexistent/tool"]]]])
        XCTAssertEqual(try Workflow.runChecks(1, q)["results"][0]["result"].s, "fail")
    }

    func testPolicyWriteScopeProviderAllowlistAndSpecialist() throws {
        let q = try policy(["write": ["studio/**"], "providers": ["claude"]])
        XCTAssertEqual(try Experts.pickSpecialist("fix", q["kind"].s, q["platforms"].strings).0, "software_engineering")
        XCTAssertEqual(try Experts.pickSpecialist("fix", "app", ["ios"]).0, "apple_engineering")
        XCTAssertEqual(Experts.writeScope(q, "qa_debug"), ["studio/**"])
        XCTAssertEqual(Experts.writeScope(q, "product_planning"), ["docs/**"])
        let w = try Projects.enqueue(q["slug"].s, "fix", "x")
        for (node, kind) in [("build", "fix"), ("qa", "qa")] {
            XCTAssertEqual(try Experts.route(w, node, kind, avoidProvider: "claude").0?["provider"].s, "claude")
        }
    }

    func testFailedAgentRunIsRetriedOneTierUp() throws {
        let q = try policy(["providers": ["claude"]])
        let w = try Projects.enqueue(q["slug"].s, "fix", "x")
        try DB.kvSet("sim", ["claude": ["fail_times": 1]])
        _ = try Experts.dispatch(w, "debug", "debug", "t", "i", Schemas.debugResult, tier: "cheap")
        let models = try DB.q("SELECT model FROM steps WHERE work_id=? ORDER BY id", w).map { $0["model"].s }
        let tiers = Config.get("providers.claude.models")
        XCTAssertEqual(models, [tiers["cheap"].s, tiers["standard"].s])
    }

    func testTransientGlitchRetriesOnlyTheCall() throws {
        let q = try policy(["providers": ["claude"]])
        let w = try Projects.enqueue(q["slug"].s, "fix", "x")
        Providers.retrySleep = { _ in }
        try DB.kvSet("sim", ["claude": ["fail_times": 2, "fail_msg": "API Error: socket hang up (ECONNRESET)"]])
        _ = try Experts.dispatch(w, "debug", "debug", "t", "i", Schemas.debugResult, tier: "cheap")
        let models = try DB.q("SELECT model FROM steps WHERE work_id=? ORDER BY id", w).map { $0["model"].s }
        XCTAssertEqual(models.count, 1)                       // retried inside one step, no tier-up
        XCTAssertEqual(try DB.kvGet("sim")["claude"]["fail_times"].int, 0)
        // the repeated attempts are visible in the trace and run health
        XCTAssertEqual(try DB.q("SELECT id FROM spans WHERE work_id=? AND kind='retry'", w).count, 2)
        XCTAssertEqual(try Spans.stats(days: 1)["call_retries"].int, 2)
        var r = RunResult(ok: false, provider: "x"); r.error = "rate limit 503"; r.throttled = true
        XCTAssertFalse(Providers.transient(r))
        r.throttled = false; r.error = "timeout"
        XCTAssertFalse(Providers.transient(r))
    }
}

final class SmallFixTests: WorkflowBase {
    override func setUpWithError() throws { try super.setUpWithError(); try Config.set("small_fix.enabled", true) }

    func testSmallFixRunsOneAgentAndNoPlanOrQA() throws {
        try DB.kvSet("sim_checks", ["pass"])
        let w = try Projects.enqueue(slug, "fix", "Split the start button into three buttons")
        let out = try Workflow.run(w)
        XCTAssertEqual(out["pipeline"].s, "small")
        XCTAssertEqual(Array(try steps(w).keys), ["quick_fix:0"])
        XCTAssertEqual(try DB.one("SELECT effort FROM steps WHERE work_id=?", w)?["effort"].s, "medium")
        XCTAssertTrue(Git.run(p["workdir"].s, "log", "--format=%s").contains("fix: Split the start button"))
        let proof = CLI.main(["proof", "\(w)"])                               // it said FAIL: a QA that never comes was missing
        XCTAssertEqual(proof.code, 0, proof.out)
        XCTAssertTrue(proof.out.contains("proven by the studio's checks") && !proof.out.contains("missing"), proof.out)
    }

    func testQuickFixChecksTheOwnersExplicitCriterionAtTheCommittedRevision() throws {
        let w = try Projects.enqueue(slug, "fix", "Correct the start label", payload: ["acceptance": "The button says Start"])
        let out = try Workflow.run(w)
        XCTAssertEqual(Set(try steps(w).keys), ["quick_fix:0", "qa:0"])
        XCTAssertEqual(out["verification"]["status"].s, "passed")
        XCTAssertTrue(out["qa"]["acceptance_checks"].arr.contains { $0["criterion"].s == "The button says Start" })
        XCTAssertEqual(try count("SELECT count(*) n FROM evidence WHERE work_id=? AND commit_sha=? AND result='pass'", w, out["candidate_sha"]), 1)
    }

    func testOneFailureRetriesSecondEscalatesToFullPipeline() throws {
        try DB.kvSet("sim_checks", ["fail", "pass"])
        let w1 = try Projects.enqueue(slug, "fix", "Timer label wrong")
        _ = try Workflow.run(w1)
        XCTAssertEqual(Set(try steps(w1).keys), ["quick_fix:0", "quick_fix:1"])
        try DB.kvSet("sim_checks", ["fail", "fail", "pass", "pass", "pass"])
        let w2 = try Projects.enqueue(slug, "fix", "Timer colour wrong")
        let out = try Workflow.run(w2)
        XCTAssertEqual(out["pipeline"].s, "full")
        XCTAssertTrue(out["quick_escalated"].s.contains("2 times"))
        XCTAssertNotNil(try steps(w2)["build:0"]); XCTAssertNotNil(try steps(w2)["qa:0"])
    }

    func testRoutingRule() throws {
        func w(_ title: String, _ pl: JSON = [:], kind: String = "fix") -> JSON { ["id": 0, "kind": J(kind), "title": J(title), "project": J(slug), "payload": pl] }
        XCTAssertTrue(Workflow.smallFix(w("Fix typo")).ok)
        XCTAssertFalse(Workflow.smallFix(w("Fix typo", kind: "feature")).ok)
        XCTAssertFalse(Workflow.smallFix(w(String(repeating: "x", count: 700))).ok)
        XCTAssertFalse(Workflow.smallFix(w("Fix typo", ["pipeline": "full"])).ok)
        XCTAssertFalse(Workflow.smallFix(w("Fix playback", ["pipeline": "small", "acceptance": "The alarm rings on time"])).ok)
        try Config.set("small_fix.enabled", false)
        XCTAssertFalse(Workflow.smallFix(w("Fix typo")).ok)
        XCTAssertTrue(Workflow.smallFix(w(String(repeating: "x", count: 700), ["pipeline": "small"])).ok)
        XCTAssertTrue(try Diag.triage().contains { $0.title.hasPrefix("Small-fix routing: off") && $0.detail == [Workflow.smallFixRule] })
    }

    func testLikelyFilesRanksBySymptomWords() throws {
        let dir = p["workdir"].s
        try Files.write(Files.join(dir, "Timer.swift"), "let countdown = 1 // countdown label")
        try Files.write(Files.join(dir, "Other.swift"), "let label = 2")
        _ = Git.run(dir, "add", "-A")
        XCTAssertEqual(Workflow.likelyFiles(dir, "countdown label is wrong", limit: 1), ["Timer.swift"])
    }
}
