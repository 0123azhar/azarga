// Port of tests/test_scheduler.py: the scheduler with stub runners and with the real workflow on Sim.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainTools

final class SchedulerTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        Config.set("notify.channels", ["sim"])
        for s in ["a", "b"] { _ = try Projects.new(s.uppercased(), parent: tmp, scaffold: false) }
    }

    func sched(_ fn: Scheduler.Runner? = nil) -> Scheduler { Scheduler(maxParallel: 2, runner: fn) }
    func work(_ id: Int) throws -> JSON { try XCTUnwrap(DB.work(id)) }

    func testFairAndOnePerProject() throws {
        var order: [String] = []
        let lock = NSLock()
        for _ in 0..<3 { _ = try Projects.enqueue("a", "feature", "x") }
        _ = try Projects.enqueue("b", "feature", "y")
        let s = sched { w in
            let p = try DB.work(w)!["project"].s
            lock.lock(); order.append(p); lock.unlock()
        }
        XCTAssertEqual(try s.tick(wait: true).count, 2)                    // one per project per round
        XCTAssertEqual(order.sorted(), ["a", "b"])
        try s.drain()
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM work WHERE state='done'")!["n"].int, 4)
    }

    func testExceptionMapping() throws {
        let until = now() + 600
        let cases: [String: StudioError] = ["quota": .waitForQuota(until: until, reason: "both throttled"), "blocked": .blocked("plug in the iPad"),
                                            "approval": .awaitingApproval("apr-1"), "cancel": .cancelled]
        var ids: [String: Int] = [:]
        for k in cases.keys.sorted() { ids[k] = try Projects.enqueue(["quota", "approval"].contains(k) ? "a" : "b", "feature", k) }
        try sched { w in throw cases[try DB.work(w)!["title"].s]! }.drain()
        XCTAssertEqual(try work(ids["quota"]!)["state"].s, "waiting_quota")
        XCTAssertEqual(try work(ids["quota"]!)["not_before"].dbl, until, accuracy: 1)
        XCTAssertEqual(try work(ids["blocked"]!)["state"].s, "blocked")
        XCTAssertEqual(try work(ids["approval"]!)["state"].s, "waiting_approval")
        XCTAssertEqual(try work(ids["cancel"]!)["state"].s, "cancelled")
        XCTAssertEqual(try DB.kvGet("sim_outbox").arr.map { $0["subject"].s }, ["Blocked: needs you"])
    }

    func testDrainWaitsForQuotaInsteadOfExiting() throws {
        let w = try Projects.enqueue("a", "feature", "q")
        var calls = 0
        let s = sched { _ in calls += 1; if calls == 1 { throw StudioError.waitForQuota(until: now() + 1, reason: "codex inside reserve") } }
        XCTAssertEqual(try sched { _ in throw StudioError.waitForQuota(until: now() + 60, reason: "x") }.drain(), "nothing runnable")
        try DB.workSet(w, ["state": "queued", "not_before": 0])
        var tick = now()
        s.clock = { tick }
        s.waitForQuotaTick = { tick += $0 }
        XCTAssertEqual(try s.drain(waitQuota: true), "nothing runnable")     // stayed until the wait passed, then ran it
        XCTAssertEqual(try work(w)["state"].s, "done")
        XCTAssertEqual(calls, 2)
    }

    func testBlockedProjectDoesNotStopOthers() throws {
        _ = try Projects.enqueue("a", "feature", "blocked")
        let wb = try Projects.enqueue("b", "feature", "ok")
        try sched { w in if try DB.work(w)!["title"].s == "blocked" { throw StudioError.blocked("device") } }.drain()
        XCTAssertEqual(try work(wb)["state"].s, "done")
    }

    func testRetryBackoffThenFailed() throws {
        let w = try Projects.enqueue("a", "feature", "flaky")
        let s = sched { _ in throw StudioError.value("boom") }
        try s.tick(wait: true)
        let r = try work(w)
        XCTAssertEqual(r["state"].s, "queued"); XCTAssertEqual(r["attempts"].int, 1)
        XCTAssertGreaterThan(r["not_before"].dbl, now())
        for _ in 0..<Config.get("max_attempts").int {
            try DB.workSet(w, ["not_before": 0])
            try s.tick(wait: true)
        }
        XCTAssertEqual(try work(w)["state"].s, "failed")
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM failures WHERE work_id=?", w)!["n"].int, 1)
    }

    func testPauseAllAndRecover() throws {
        let w = try Projects.enqueue("a", "feature", "x")
        try Projects.pauseAll()
        XCTAssertEqual(try sched { _ in }.tick(wait: true), [])
        try Projects.pauseAll(false)
        try DB.workSet(w, ["state": "running"])                            // as if the process died mid-run
        let s = sched { _ in }
        XCTAssertEqual(try s.recover(), [w])
        try s.drain()
        XCTAssertEqual(try work(w)["state"].s, "done")
    }

    func testLockIsExclusive() throws {
        let s1 = sched(), s2 = sched()
        try s1.lock()
        XCTAssertTrue(Scheduler.isRunning())
        XCTAssertThrowsError(try s2.lock())
        s1.unlock()
        try s2.lock()
        s2.unlock()
        XCTAssertFalse(Scheduler.isRunning())
    }

    func testQuotaWaitResumesAfterReset() throws {
        let w = try Projects.enqueue("a", "feature", "x")
        var calls = 0
        let s = sched { _ in
            calls += 1
            if calls == 1 { throw StudioError.waitForQuota(until: now() + 600, reason: "throttled") }
        }
        try s.tick(wait: true)
        XCTAssertEqual(try s.tick(wait: true), [])                         // before the reset
        try DB.workSet(w, ["not_before": now() - 1])
        try s.drain()
        XCTAssertEqual(try work(w)["state"].s, "done")
    }
}

/// The real workflow under the scheduler, with a simulated throttle switching providers mid-pipeline.
final class SchedulerWorkflowTests: WorkflowBase {
    func testTwoProjectsWithThrottle() throws {
        let q = try Projects.new("Second", parent: tmp, scaffold: false)
        try DB.kvSet("sim", ["claude": ["throttle_until": .double(now() + 3600)], "codex": ["used_pct": 30]])
        let w1 = try Projects.enqueue(slug, "feature", "One")
        let w2 = try Projects.enqueue(q["slug"].s, "fix", "Two")
        try Scheduler(maxParallel: 2).drain()
        XCTAssertEqual(try DB.work(w1)?["state"].s, "done"); XCTAssertEqual(try DB.work(w2)?["state"].s, "done")
        XCTAssertNotNil(try DB.one("SELECT 1 FROM steps WHERE provider='claude' AND state='throttled'"))
        XCTAssertTrue(try DB.auditVerify().ok)
    }

    func testLeaseIsRenewedWhileWorkRuns() throws {
        _ = try Projects.new("Longrun", parent: tmp, scaffold: false)
        let id = try Projects.enqueue("longrun", "fix", "slow")
        Config.set("lease_ttl_s", 0.6)
        let renewed = DispatchSemaphore(value: 0)
        var heldLate = false
        let s = Scheduler(maxParallel: 1) { _ in
            XCTAssertEqual(renewed.wait(timeout: .now() + 10), .success)
            heldLate = !(try DB.leaseAcquire("repo:longrun", "sync:other"))
        }
        s.didRenewLease = { renewed.signal() }
        XCTAssertEqual(try s.tick(wait: true), [id])
        XCTAssertTrue(heldLate)                                                      // still protected after the first lease would have run out
        XCTAssertTrue(try DB.leaseAcquire("repo:longrun", "sync:other"))             // released once the work finished
    }

    func testExpiredApprovalHandsWorkToOwner() throws {
        _ = try Projects.new("Lapse", parent: tmp, scaffold: false)
        let id = try Projects.enqueue("lapse", "release", "Ship")
        let (aid, _) = try Approvals.request("lapse", "upload", ["v": "1"], workId: id, ttlS: 3600)
        try DB.workSet(id, ["state": "waiting_approval", "blocker": "approval \(aid)"])
        XCTAssertEqual(try Decide.items().count, 1)                                  // a live request: shown as an approval
        try DB.x("UPDATE approvals SET expires=? WHERE id=?", now() - 1, aid)
        try Approvals.expire()
        XCTAssertEqual(try DB.work(id)?["state"].s, "blocked")
        XCTAssertEqual(try Decide.items().count, 1)                                  // the owner sees it and can ask again
    }

    func testFinishedWorkClosesItsFailures() throws {
        _ = try Projects.new("Heal", parent: tmp, scaffold: false)
        let id = try Projects.enqueue("heal", "fix", "flaky"), other = try Projects.enqueue("heal", "fix", "later")
        for w in [id, other] { try DB.x("INSERT INTO failures(ts,project,work_id,check_name,symptoms) VALUES(?,?,?,?,?)", now(), "heal", w, "verify", "boom") }
        try DB.workSet(other, ["state": "paused"])
        let s = Scheduler(maxParallel: 1) { _ in }
        XCTAssertEqual(try s.tick(wait: true), [id])
        XCTAssertEqual(try DB.q("SELECT work_id FROM failures WHERE state='open'").map { $0["work_id"].int }, [other])
    }

    func testCancelledWhileRunningStaysCancelled() throws {
        _ = try Projects.new("Stop", parent: tmp, scaffold: false)
        let id = try Projects.enqueue("stop", "fix", "x")
        let s = Scheduler(maxParallel: 1) { w in
            _ = try Projects.setWorkState(w, "cancel")                               // the owner cancels; the agent dies with some error
            throw StudioError.runtime("agent process ended")
        }
        XCTAssertEqual(try s.tick(wait: true), [id])
        XCTAssertEqual(try DB.work(id)?["state"].s, "cancelled")                     // not queued again as a retry
    }
}

final class BugHuntSchedulerTests: Base {
    // A quota wait whose reset time already passed made the item runnable again on the next tick: a hot loop of runs and audits.
    func testPastQuotaWaitBacksOff() throws {
        let id = try project()
        let s = Scheduler(maxParallel: 1) { _ in throw StudioError.waitForQuota(until: now() - 100, reason: "reserve") }
        try s.tick(wait: true)
        let w = try DB.work(id)!
        XCTAssertEqual(w["state"].s, "waiting_quota")
        XCTAssertGreaterThan(w["not_before"].dbl, now() + 60)
    }
}
