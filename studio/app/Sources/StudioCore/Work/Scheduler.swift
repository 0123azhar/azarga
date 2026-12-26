// Single-process scheduler: picks runnable work fairly across projects and runs it on a bounded number of threads
// (SwilChain's FairScheduler, one group per project; the repo lease is the claim).
//
// Outcome mapping: waitForQuota -> waiting_quota (not_before = reset); blocked -> blocked + blocking notification (other projects
// continue); awaitingApproval -> waiting_approval; paused -> queued/paused; cancelled -> cancelled; anything else -> retry with
// backoff up to max_attempts, then failed with a failure record. On start, `running` rows are requeued and resume from their
// checkpoint; one that is cut off again and again in the same step fails like any other.
@_spi(Internal) import SwilChainCore
import Foundation

public final class Scheduler {
    public typealias Runner = (Int) throws -> Void

    public let maxParallel: Int
    var clock = { now() }
    var waitForQuotaTick: (Double) -> Void = Thread.sleep(forTimeInterval:)
    var didRenewLease: (() -> Void)?
    let runner: Runner
    let jobs: FairScheduler
    private let over = NSCondition()                              // signalled when a run is over; guards `running`
    private var running = 0
    private var lockFd: Int32 = -1

    public init(maxParallel: Int? = nil, runner: Runner? = nil) {
        self.maxParallel = max(1, maxParallel ?? Config.get("max_parallel").int)     // 0 would accept work and never run any
        self.runner = runner ?? { try Workflow.run($0) }
        jobs = FairScheduler(maxParallel: self.maxParallel, threadPrefix: "studio-work-")
    }

    // -------------------------------------------------- lifecycle
    static func lockPath() -> String { Files.join(Config.home(), "scheduler.lock") }

    /// Take the single-scheduler lock. Throws `.runtime` when another scheduler holds it.
    public func lock() throws {
        try Files.mkdir(Config.home())
        let fd = open(Scheduler.lockPath(), O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw StudioError.runtime("cannot open the scheduler lock") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            throw StudioError.runtime("another scheduler holds the lock")
        }
        ftruncate(fd, 0)
        let pid = Array("\(getpid())".utf8)
        _ = pid.withUnsafeBytes { write(fd, $0.baseAddress, pid.count) }
        lockFd = fd
    }

    public func unlock() {
        if lockFd >= 0 {
            flock(lockFd, LOCK_UN)
            close(lockFd)
            lockFd = -1
        }
    }

    /// Is a scheduler (in any process) holding the lock right now?
    public static func isRunning() -> Bool {
        let fd = open(lockPath(), O_RDWR)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return true
    }

    /// Whether a run of this item is under way, also one that its owner has stopped and that has not taken notice yet.
    static func hasRun(_ w: JSON) throws -> Bool {
        try isRunning() && DB.one("SELECT 1 FROM leases WHERE resource=? AND holder=? AND expires>?", "repo:\(w["project"].s)", "work:\(w["id"].int)", now()) != nil
    }

    /// After a crash or restart: requeue what was running; the workflow resumes from its checkpoint. A run that was cut off before and
    /// has finished no step since then may be what takes the scheduler down, and with it the work of every other app: that counts as a
    /// failed attempt.
    @discardableResult
    public func recover() throws -> [Int] {
        let rows = try DB.q("SELECT w.id, w.project, f.next, f.updated, (SELECT MAX(ts) FROM audit WHERE event='work.recovered' AND work_id=w.id) cut "
            + "FROM work w LEFT JOIN wf f ON f.work_id=w.id WHERE w.state='running'")
        try DB.x("UPDATE steps SET state='paused' WHERE state='running'")       // nobody works on them: they wait to be resumed
        try DB.x("DELETE FROM leases WHERE holder LIKE 'work:%'")               // also of items that their owner has stopped since
        for r in rows {
            let id = r["id"].int
            if r["cut"].dbl > r["updated"].dbl {
                try Scheduler.attemptFailed(r["project"].s, id, "the studio stopped again while it worked on the step \(firstNonEmpty(r["next"].s, "before the first one"))")
            } else { try DB.workSet(id, ["state": "queued", "not_before": 0]) }
            try DB.audit("work.recovered", project: r["project"].str, work: id)
        }
        return rows.map { $0["id"].int }
    }

    // -------------------------------------------------- picking
    /// Runnable work, least recently served project first.
    func candidates() throws -> [Job] {
        try Self.line(clock()).map { Job(id: $0["id"].int, group: $0["project"].s) }
    }

    /// The items that could start at `t`, in the order in which they do: none while everything is paused or the stored settings do not apply.
    static func line(_ t: Double) throws -> [JSON] {
        if try DB.kvGet("paused_all").truthy || Config.damage() != nil { return [] }
        return try DB.q("SELECT w.id, w.project, w.title FROM work w JOIN projects p ON p.slug=w.project WHERE w.state IN ('queued','waiting_quota') "
            + "AND w.not_before<=? AND p.state='active' ORDER BY p.served ASC, w.priority DESC, w.id ASC", t)
    }

    /// The repo lease: one writer per project repository.
    static func claim(_ j: Job) throws -> Bool { try DB.leaseAcquire("repo:\(j.group)", "work:\(j.id)") }

    /// At most `n` items, at most one per project per pick (fairness and one repo writer), none of a project already running.
    func pick(_ n: Int) throws -> [JSON] {
        if n <= 0 { return [] }
        let pending = try candidates()
        return try Blocking.wait { [jobs] in try await jobs.pick(n, from: pending, claim: { try Scheduler.claim($0) }) }.map { ["id": .int($0.id), "project": .string($0.group)] }
    }

    // -------------------------------------------------- running
    func runOne(_ workId: Int, _ project: String) {
        // The repo lease expires after lease_ttl_s; work often runs longer. Renew it while the work runs, or a sync from the app
        // could take the lease and move the branch under a working agent.
        let stop = DispatchSemaphore(value: 0), every = max(1, Config.get("lease_ttl_s").dbl / 3)
        let beat = Thread {
            var renewed = self.clock()
            // While the Mac sleeps a wait stands still and the lease runs out: a look at the clock every 2 s renews it soon after.
            while stop.wait(timeout: .now() + min(every, 2)) == .timedOut {
                guard self.clock() - renewed >= every, (try? DB.leaseAcquire("repo:\(project)", "work:\(workId)")) == true else { continue }
                renewed = self.clock()
                self.didRenewLease?()
            }
        }
        beat.name = "studio-lease-\(workId)"
        beat.start()
        defer { stop.signal() }
        var began = false                                         // one that could not begin says nothing about what the agents have changed
        do {
            do {
                // Without this check the item would fail again and again with whatever error came first, and use up its attempts.
                if let p = try DB.project(project) {
                    if let trouble = AppFolder.trouble(p) {
                        try DB.workSet(workId, ["next_action": trouble.fix + " The work then continues by itself."])
                        throw StudioError.blocked("\(AppFolder.blocker) \(trouble.why)")
                    }
                    if try AppFolder.mend(p) { Activity.append(workId, "→ the studio's own copy of the app was gone; made it again from its branch") }
                }
                if let p = try? DB.project(project), Restore.isSelf(p["repo"].s) {   // the studio improving itself: guard rail first
                    _ = try? Restore.save(repo: p["repo"].s, note: "before work #\(workId)", auto: true)
                }
                if let p = try DB.project(project) {
                    _ = try? OwnerEdits.dropCancelled(p)
                    // Never leave edits stranded: commit leftovers (undoable). What this item left half-finished it goes on with.
                    if try !OwnerEdits.goesOn(p, work: workId) { _ = try? Sync.run(project, .save, haveLease: true) }
                    // With a factory each item has its own branch. Else pick up the owner's new commits when the studio branch is only behind.
                    if try !Factory.begin(p, work: workId) { _ = try? Sync.run(project, .ff, haveLease: true) }
                    try OwnerEdits.begin(p, work: workId)
                    began = true
                    try Experts.control(workId)                              // the index of a large app takes a while
                    let index = (try? Rag.ingestProject(project)) ?? [:], fresh = index["added"].int + index["updated"].int
                    if fresh > 0 { Activity.append(workId, "📚 indexed \(fresh) new or changed files and records for the specialists") }
                }
                try runner(workId)
                try DB.workSet(workId, ["state": "done", "last_result": try Workflow.advisedAgainst(workId) ?? "done", "next_action": "", "blocker": ""])
                Scheduler.resolveFailures(workId)
                _ = try? Factory.finished(work: workId)                          // its next round looks again if this could not be written
                // The work is finished: a failed tidy-up or audit write must not send it down the retry path and run it again.
                if let p = try? DB.project(project) { _ = try? Workflow.cleanupWorkBranches(workId, p) }
                _ = try? DB.audit("work.done", project: project, work: workId)
            } catch _ where Scheduler.ownerStopped(workId) {
                // The owner cancelled or paused it while it ran, and the run ended some other way (its agent was stopped, a quota
                // wait, a block): the owner's choice stands. Without this a cancelled item was queued again as a retry.
                _ = try? DB.audit("work.stopped_by_owner", project: project, work: workId)
            } catch StudioError.waitForQuota(let until, let reason) {
                // a reset time already past would make it runnable again on the next tick: a hot loop of runs and audits
                try DB.workSet(workId, ["state": "waiting_quota", "not_before": until <= now() ? now() + 900 : until, "blocker": reason.cut(300)])
                try DB.audit("work.waiting_quota", project: project, work: workId, ["until": .double(until), "reason": J(reason.cut(200))])
            } catch StudioError.awaitingApproval(let id) {
                try DB.workSet(workId, ["state": "waiting_approval", "blocker": "approval \(id)"])
                try DB.audit("work.waiting_approval", project: project, work: workId, ref: id)
            } catch StudioError.blocked(let why) {
                try DB.workSet(workId, ["state": "blocked", "blocker": why.cut(300)])
                let quick = (try? DB.work(workId))??["next_action"].s ?? ""     // the proof gate's quick checks, numbered
                let gate = why.hasPrefix("verification needed:")
                let pend: JSON? = gate ? nil : ((try? Workflow.ownerPending(workId)) ?? nil)
                let list = zip(pend?["ids"].strings ?? [], pend?["checks"].strings ?? []).enumerated().map { "\($0.offset + 1). [\($0.element.0)] \($0.element.1.cut(120))" }
                let recommendation = gate
                    ? (quick.isEmpty ? "test the reported behavior yourself, then answer Works or Still fails in the Studio app"
                                     : quick + " Answer in the Studio app or with `studio decide`.")
                    : why.hasPrefix(AppFolder.blocker) ? quick
                    : pend != nil
                    ? "if you tested it, answer Works or Still fails for \(list.joined(separator: " ")) in the Studio app or with `studio decide` "
                      + "(owner proof that completes the evidence finishes the work); otherwise resolve it and choose “try again”"
                    : "resolve it, then choose “try again” in the Studio app (or `studio resume --work \(workId)`)"
                try Notify.send(project, "Blocked: needs you", Notify.body(why, recommended: recommendation,
                    costOfWaiting: "this item waits; other projects continue"), urgency: "blocking")
                try DB.audit("work.blocked", project: project, work: workId, ["reason": J(why.cut(200))])
            } catch StudioError.paused {
                if try DB.work(workId)?["state"].s == "running" { try DB.workSet(workId, ["state": "queued"]) }   // picked up again once lifted
                try DB.audit("work.paused", project: project, work: workId)
            } catch StudioError.cancelled {
                try DB.workSet(workId, ["state": "cancelled"])
                try DB.audit("work.cancelled", project: project, work: workId)
            } catch { try Scheduler.attemptFailed(project, workId, "\(error)") }
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("studio: could not record the outcome of work \(workId): \(error)\n".utf8))
        }
        if let p = (try? DB.project(project)) ?? nil {
            if began { OwnerEdits.end(p, work: workId) }
            _ = try? OwnerEdits.dropCancelled(p)
        }
        _ = try? DB.leaseRelease("repo:\(project)", "work:\(workId)")
        _ = try? DB.x("UPDATE projects SET served=? WHERE slug=?", clock(), project)
    }

    /// One more attempt at the item failed: try it again later or, once `max_attempts` is reached, hand it to the owner.
    private static func attemptFailed(_ project: String, _ workId: Int, _ msg: String) throws {
        let attempts = (try DB.work(workId)?["attempts"].int ?? 0) + 1
        if attempts >= Config.get("max_attempts").int {
            try DB.workSet(workId, ["state": "failed", "attempts": attempts, "last_result": msg.cut(300)])
            try Scheduler.recordFailure(project, workId, "workflow", msg.tail(1500), attempts: "[\(attempts)]", next: "owner review")
            try Notify.send(project, "Work failed", Notify.body("Work \(workId) failed \(attempts) times: \(msg.cut(200))",
                                                               recommended: "open the Studio app (or `studio status`) and the failure record"), urgency: "blocking")
            try DB.audit("work.failed", project: project, work: workId, ["error": J(msg.cut(200))])
        } else {
            try DB.workSet(workId, ["state": "queued", "attempts": attempts, "not_before": now() + min(3600, 30 * pow(2, Double(attempts))),
                                    "last_result": msg.cut(300)])
            try DB.audit("work.retry", project: project, work: workId, ["attempts": .int(attempts), "error": J(msg.cut(200))])
        }
    }

    static func ownerStopped(_ workId: Int) -> Bool {
        ["cancelled", "paused"].contains(((try? DB.work(workId)) ?? nil)?["state"].s ?? "")
    }

    /// One open record per work item and check: the same check failing again (a later QA round, an owner retry, an agent
    /// recording it twice) updates that record instead of adding a duplicate. Returns its id.
    @discardableResult
    static func recordFailure(_ project: String, _ workId: Int?, _ check: String, _ symptoms: String, attempts: String = "[]",
                              verification: String = "", next: String) throws -> Int {
        let name = check.cut(100), body = DB.redact(symptoms).cut(1500)
        if let f = try DB.one("SELECT id FROM failures WHERE work_id IS ? AND check_name=? AND state='open' ORDER BY id DESC LIMIT 1", workId, name) {
            try DB.x("UPDATE failures SET ts=?, symptoms=?, attempts=?, verification=?, next_action=? WHERE id=?",
                     now(), body, attempts, verification, next.cut(300), f["id"].int)
            return f["id"].int
        }
        return try DB.x("INSERT INTO failures(ts,project,work_id,check_name,symptoms,attempts,verification,next_action) VALUES(?,?,?,?,?,?,?,?)",
                        now(), project, workId, name, body, attempts, verification, next.cut(300)).lastRowId
    }

    /// Work that finished has fixed what its earlier attempts recorded as failures (a debug loop that gave up, a crashed run):
    /// close them, or every later release manifest lists them as unresolved. QA findings a product was packaged with stay open.
    /// A finished build also closes what items of the app recorded before they were cancelled or failed for good, as the suggestions see it (Suggest.swift).
    static func resolveFailures(_ workId: Int) {
        let st = ((try? DB.one("SELECT state FROM wf WHERE work_id=?", workId)) ?? nil).flatMap { JSON.parse($0["state"].str) } ?? [:]
        let keep = Set(st["qa"]["unresolved"].arr.map { $0.int })
        for f in (try? DB.q("SELECT id FROM failures WHERE work_id=? AND state='open'", workId)) ?? [] where !keep.contains(f["id"].int) {
            _ = try? DB.x("UPDATE failures SET state='resolved' WHERE id=?", f["id"].int)
        }
        guard let w = (try? DB.work(workId)) ?? nil, AppState.buildKinds.contains(w["kind"].s) else { return }
        _ = try? DB.x("UPDATE failures SET state='resolved' WHERE state='open' AND project=? AND work_id IN "
            + "(SELECT id FROM work WHERE project=? AND state IN ('cancelled','failed'))", w["project"], w["project"])
    }

    /// What has to go on when no work is left: expired leases and approvals, batched notifications and pushes that failed, old test results and
    /// screenshots of the desktop, and the audit log's file. Every round does it. A scheduler ends when nothing is runnable, so the open app does it while none runs.
    public static func housekeeping() throws {
        for lease in try DB.leasesExpire() { try DB.audit("lease.expired", ref: lease["resource"].str, ["holder": lease["holder"]]) }
        try Approvals.expire()
        try Notify.flush()
        Diag.tidyArtifacts()
        Privacy.purgeScreenshots(spare: 600)
        AuditLog.keepUp()
    }

    /// One scheduling round. Returns the ids started.
    @discardableResult
    public func tick(wait: Bool = false) throws -> [Int] {
        try Scheduler.housekeeping()
        try AppFolder.resume()
        try Notify.popup()
        if !Config.get("providers.claude.sim").truthy { Quota.autoRefresh(); VSCodeBridge.monitor(); Factory.autoRound(); DeviceData.resumeSoon() }
        let started = try Blocking.wait { [self] in try await jobs.tick({ _ in try self.candidates() }, claim: { try Scheduler.claim($0) }, starting: { j in
            try DB.tx {                                          // both or none: an item marked as running that did not start would stay so
                try DB.workSet(j.id, ["state": "running"])
                try DB.audit("work.started", project: j.group, work: j.id)
            }
            self.over.withLock { self.running += 1 }
        }) { [self] j in
            runOne(j.id, j.group)
            over.withLock { running -= 1; over.broadcast() }
        } }
        if wait { waitAll() }
        return started.map(\.id)
    }

    /// Block until every started item has finished.
    public func waitAll() { try! Blocking.wait { [jobs] in await jobs.waitAll() } }

    /// Foreground service loop (`studio serve`).
    public func loop(until: Double? = nil) throws {
        try lock()
        defer {
            waitAll()
            unlock()
        }
        try recover()
        while until == nil || now() < until! {
            do { try tick() } catch { Scheduler.roundFailed(error) }
            Thread.sleep(forTimeInterval: Config.get("tick_s").dbl)
        }
    }

    /// One bad round (a busy database, a full disk, a failed push) must not end a scheduler that has work left.
    private static func roundFailed(_ error: Error) {
        try? FileHandle.standardError.write(contentsOf: Data("studio: scheduling round failed: \(error)\n".utf8))
    }

    /// Run until nothing is runnable now (tests, soak, `studio run --drain`). A free slot takes the next item at once, however long the other
    /// items need. waitQuota (how the app starts it): stop only when nothing is left. Until then look again every `tick_s` for work that waits
    /// for provider quota (each round refreshes usage, which lifts the waits once a provider has room) or for its next attempt, because no
    /// other process wakes it, and go on after a round that failed. maxTicks: stop after so many rounds that started
    /// something. Returns why it stopped.
    @discardableResult
    public func drain(maxTicks: Int? = nil, waitQuota: Bool = false) throws -> String {
        defer { waitAll() }
        let pause = max(1, Config.get("tick_s").dbl)
        var ran = 0
        while true {
            let before = inProgress()
            do {
                if try !tick().isEmpty {
                    ran += 1
                    if ran == maxTicks { return "ran \(ran) rounds" }
                } else if before > 0 {
                    waitForEnd(of: before, pause)
                } else if try DB.kvGet("paused_all").truthy {
                    return "everything paused"
                } else if waitQuota, try Decide.left() > 0 {
                    if try recover().isEmpty { waitForQuotaTick(pause) }     // nothing runs here, so what is marked as running lost its run
                } else { return Config.damage() ?? "nothing runnable" }
            } catch {
                guard waitQuota else { throw error }
                Scheduler.roundFailed(error)
                waitForQuotaTick(pause)
            }
        }
    }

    /// How many items hold a slot. A run that is over gives its slot back a moment later: until then the next round could not use it.
    private func inProgress() -> Int {
        while true {
            let runs = over.withLock { running }, slots = maxParallel - (try! Blocking.wait { [jobs] in await jobs.reap() })
            if slots <= runs { return slots }
            usleep(100)
        }
    }

    /// Wait until one of `n` runs is over, at most `seconds`.
    private func waitForEnd(of n: Int, _ seconds: Double) {
        let end = Date(timeIntervalSinceNow: seconds)
        over.withLock { while running >= n, over.wait(until: end) {} }
    }

    /// Work in active apps waiting for provider quota.
    public static func quotaWaiting() throws -> Int {
        try DB.one("SELECT COUNT(*) n FROM work w JOIN projects p ON p.slug=w.project WHERE w.state='waiting_quota' AND p.state='active'")!["n"].int
    }
}
