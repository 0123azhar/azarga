// Port of tests/test_scheduler.py: the scheduler with stub runners and with the real workflow on Sim.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainTools

final class SchedulerTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try Config.set("notify.channels", ["sim"])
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
        XCTAssertNotNil(try DB.one("SELECT 1 FROM audit WHERE work_id=? AND event='work.waiting_approval'", ids["approval"]!), "Diagnostics counts the wait from here")
        XCTAssertEqual(try work(ids["cancel"]!)["state"].s, "cancelled")
        XCTAssertEqual(try DB.kvGet("sim_outbox").arr.map { $0["subject"].s }, ["Blocked: needs you"])
    }

    /// Only a button indexed an app, so its specialists searched an index without its docs and code.
    func testAnAppIsIndexedWhenWorkOnItStarts() throws {
        let root = try XCTUnwrap(DB.project("a"))["workdir"].s, w = try Projects.enqueue("a", "feature", "x")
        try Files.write(Files.join(root, "docs/alarm.md"), "# Alarm\n\nThe quokka alarm rings at seven.\n")
        checkedGit(root, "add", "-A"); checkedGit(root, "commit", "-qm", "docs")
        var found: [String] = []
        try sched { _ in found = try Rag.search("project:a", "quokka alarm").map { $0["source"].s } }.tick(wait: true)
        XCTAssertEqual(found, ["docs/alarm.md"])
        XCTAssertTrue(Files.read(Activity.path(w))?.contains("📚 indexed") == true)
    }

    /// No work is left, so no scheduler runs: the open app calls this. Before, all of it waited for the next piece of work.
    func testHousekeepingGoesOnWithoutWork() throws {
        let w = try Projects.enqueue("a", "feature", "x"), old = now() - 3 * 86400, dir = Config.artifacts("a", w)
        try DB.x("UPDATE work SET state='done', updated=? WHERE id=?", old, w)
        XCTAssertTrue(try DB.leaseAcquire("repo:a", "a scheduler that crashed", ttl: -1))
        try Notify.send("a", "Not urgent", "x")
        for f in ["test-ios.xcresult/Info.plist", "desktop-old.png", "desktop-new.png", "test-ios.log"] { try Files.write(Files.join(dir, f), "x") }
        for f in ["test-ios.xcresult", "desktop-old.png", "test-ios.log"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: old)], ofItemAtPath: Files.join(dir, f))
        }
        Diag.lastTidy = 0                                                  // it is hourly, and other tests ran a round
        XCTAssertFalse(Scheduler.isRunning())
        try Scheduler.housekeeping()
        XCTAssertEqual(Files.ls(dir).sorted(), ["desktop-new.png", "test-ios.log"])
        XCTAssertEqual(try DB.q("SELECT resource FROM leases").count, 0)
        XCTAssertEqual(try DB.kvGet("sim_outbox").arr.map { $0["subject"].s }, ["Studio digest (1 items)"])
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

    /// A failed run is tried again a little later. The scheduler that the app starts ended before that, and nothing started another one.
    func testDrainStaysForTheNextAttempt() throws {
        let w = try Projects.enqueue("a", "feature", "x")
        var calls = 0, tick = now()
        let s = sched { _ in calls += 1; if calls == 1 { throw StudioError.runtime("the network connection was lost") } }
        s.clock = { tick }
        s.waitForQuotaTick = { tick += max($0, 60) }
        XCTAssertEqual(try s.drain(waitQuota: true), "nothing runnable")
        XCTAssertEqual(try work(w)["state"].s, "done")
        XCTAssertEqual(calls, 2)
    }

    /// One failed round (a full disk) ended the scheduler, and left an item marked as running that nobody ran.
    func testDrainGoesOnAfterAFailedRound() throws {
        let w = try Projects.enqueue("a", "feature", "x"), s = sched { _ in }
        try DB.x("CREATE TRIGGER full BEFORE INSERT ON audit WHEN NEW.event='work.started' BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END")
        var meanwhile: [String] = []
        s.waitForQuotaTick = { _ in
            meanwhile.append((try? self.work(w)["state"].s) ?? "")
            _ = try? DB.x("DROP TRIGGER full")
        }
        XCTAssertThrowsError(try s.drain(), "nobody waits for a better time")
        XCTAssertEqual(try s.drain(waitQuota: true), "nothing runnable")
        XCTAssertEqual(meanwhile, ["queued"])
        XCTAssertEqual(try work(w)["state"].s, "done")
    }

    /// The run is over, but its outcome could not be stored: the item was "running" until somebody started the studio again.
    func testDrainTakesUpAnItemThatLostItsRun() throws {
        let w = try Projects.enqueue("a", "feature", "x")
        var calls = 0
        let s = sched { _ in
            calls += 1
            try DB.x(calls == 1 ? "CREATE TRIGGER full BEFORE UPDATE ON work BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END" : "SELECT 1")
        }
        s.waitForQuotaTick = { _ in _ = try? DB.x("DROP TRIGGER full") }
        XCTAssertEqual(try s.drain(waitQuota: true), "nothing runnable")
        XCTAssertEqual(try work(w)["state"].s, "done")
        XCTAssertEqual(calls, 2)
    }

    /// The next item of one app waited until the item of another app was finished, although a slot was free.
    func testAFreeSlotTakesTheNextItemAtOnce() throws {
        let slow = try Projects.enqueue("a", "feature", "slow"), quick = DispatchSemaphore(value: 0)
        for _ in 0..<2 { _ = try Projects.enqueue("b", "feature", "quick") }
        var both = false
        let s = sched { w in
            if w != slow { quick.signal(); return }
            both = quick.wait(timeout: .now() + 10) == .success && quick.wait(timeout: .now() + 10) == .success
        }
        XCTAssertEqual(try s.drain(), "nothing runnable")
        XCTAssertTrue(both, "both items of b ran while the one of a did")
        XCTAssertEqual(sched().maxParallel, 2)
        XCTAssertEqual(Scheduler(maxParallel: 0).maxParallel, 1, "with no slot at all, work would be accepted and never run")
    }

    /// A run that takes the scheduler down did so again on every start, and cut off the work of the other apps each time.
    func testAnItemThatIsCutOffAgainAndAgainFails() throws {
        let w = try Projects.enqueue("a", "feature", "x"), s = sched { _ in }, limit = Config.get("max_attempts").int
        func cutOff() throws -> JSON {
            try DB.workSet(w, ["state": "running"])
            XCTAssertEqual(try s.recover(), [w])
            return try work(w)
        }
        for step in ["plan", "build"] {                                    // two restarts of the Mac, with progress in between
            try Workflow.save(w, step, ["work_id": .int(w), "project": "a"])
            let r = try cutOff()
            XCTAssertEqual(r["state"].s, "queued", step); XCTAssertEqual(r["attempts"].int, 0, step); XCTAssertEqual(r["not_before"].dbl, 0, step)
        }
        for n in 1..<limit {
            let r = try cutOff()
            XCTAssertEqual(r["state"].s, "queued"); XCTAssertEqual(r["attempts"].int, n)
            XCTAssertGreaterThan(r["not_before"].dbl, now(), "the other apps go first")
        }
        XCTAssertEqual(try cutOff()["state"].s, "failed")
        XCTAssertTrue(try DB.one("SELECT symptoms FROM failures WHERE work_id=?", w)?["symptoms"].s.contains("the step build") == true)
        XCTAssertEqual(try DB.kvGet("sim_outbox").arr.map { $0["subject"].s }, ["Work failed"])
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

    // The scheduler died in a run and the owner cancelled the item: its lease kept the app's folder closed for up to half an hour.
    func testRecoverGivesTheFoldersOfStoppedRunsBack() throws {
        let w = try Projects.enqueue("a", "feature", "x"), next = try Projects.enqueue("a", "feature", "y")
        for holder in ["work:\(w)", "sync:1"] { XCTAssertTrue(try DB.leaseAcquire(holder == "sync:1" ? "repo:b" : "repo:a", holder)) }
        try DB.workSet(w, ["state": "cancelled"])
        let s = sched { _ in }
        try s.recover()
        XCTAssertEqual(try DB.q("SELECT holder FROM leases").map { $0["holder"].s }, ["sync:1"], "another process may still hold this one")
        XCTAssertEqual(try s.tick(wait: true), [next])
    }

    // Work was queued with every plan in its reserve, and the answer was "The studio has started working" for a start 40 hours away.
    func testAStartThatHasToWaitForAPlanSaysUntilWhen() throws {
        let starter = Decide.starter
        Decide.starter = {}
        defer { Decide.starter = starter }
        _ = try Projects.enqueue("a", "feature", "x")
        XCTAssertEqual(try Decide.maybeStart(), " The studio has started working.")
        for (provider, hours) in [("claude", 40.0), ("codex", 90.0)] { try Quota.markThrottled(provider, now() + hours * 3600, "test") }
        for name in Providers.names() where !["claude", "codex"].contains(name) { try Config.set("providers.\(name).enabled", false) }
        let said = try Decide.maybeStart()
        XCTAssertTrue(said.hasPrefix(" The studio is on, but no agent can start before \(AppState.when(now() + 40 * 3600).prefix(3))"), said)
        XCTAssertTrue(said.contains("claude: throttled"), said)
        XCTAssertFalse(said.contains("has started working"), said)
    }

    // With damaged settings every setting has its default, so a provider that the owner had switched off worked again.
    func testNoWorkStartsWhileTheSettingsAreDamaged() throws {
        let w = try Projects.enqueue("a", "feature", "x"), f = Files.join(Config.home(), "config.json"), good = try XCTUnwrap(Files.read(f)), starter = Decide.starter
        let started = Locked(0)
        Decide.starter = { started.withValue { $0 += 1 } }
        defer { Decide.starter = starter; chmod(f, 0o600) }
        chmod(f, 0)                                                          // the next change of a setting replaced a file that could not be read
        XCTAssertTrue(Config.damage()?.contains("cannot be read") == true)
        XCTAssertThrowsError(try Config.set("tick_s", 5))
        chmod(f, 0o600)
        XCTAssertEqual(Files.read(f), good)
        try Files.write(f, good + "}")
        let end = try sched { _ in XCTFail("work ran") }.drain()
        XCTAssertTrue(end.contains("is not valid JSON"), end)
        for said in [try Decide.maybeStart(), try AppState.start(), try Decide.statusLine()] {
            XCTAssertTrue(said.contains("No work starts: ") && said.contains("is not valid JSON"), said)
        }
        XCTAssertEqual(started.v, 0)
        try Files.write(f, good)
        XCTAssertEqual(try Decide.maybeStart(), " The studio has started working.")
        try sched { _ in }.drain()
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
        try Config.set("lease_ttl_s", 0.6)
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

    /// They stayed open for ever: 22 records of one cancelled item, in the triage and in every later release manifest.
    func testAFinishedBuildClosesTheRecordsOfItemsGivenUpBefore() throws {
        _ = try Projects.new("Heal", parent: tmp, scaffold: false)
        let given = try Projects.enqueue("heal", "fix", "given up"), waiting = try Projects.enqueue("heal", "fix", "waits for the owner")
        for w in [given, waiting] { try Scheduler.recordFailure("heal", w, "device", "no proof", next: "") }
        try DB.workSet(given, ["state": "cancelled"])
        try DB.workSet(waiting, ["state": "blocked"])
        func open() throws -> [Int] { try DB.q("SELECT work_id FROM failures WHERE state='open' ORDER BY id").map { $0["work_id"].int } }
        func finish(_ kind: String) throws { _ = try Projects.enqueue("heal", kind, "next"); try Scheduler(maxParallel: 1) { _ in }.tick(wait: true) }
        try finish("qa")
        XCTAssertEqual(try open(), [given, waiting])                                  // a check alone changes nothing in the app
        try finish("fix")
        XCTAssertEqual(try open(), [waiting])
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
