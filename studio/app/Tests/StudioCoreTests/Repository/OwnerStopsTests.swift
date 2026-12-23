// The owner stops work, edits and lets it go on, at every moment of a run: what they change after an agent has ended stays theirs.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class OwnerStopsTests: WorkflowBase {
    private var repo: String { p["workdir"].s }
    private let fixed = "docs/sim/quick_fix.md"                                       // what the simulated agent of a small fix writes
    private func at(_ name: String) -> String { Files.join(tmp, name) }
    private func file(_ path: String) -> String? { Files.read(Files.join(repo, path)) }
    private func write(_ path: String, _ text: String) throws { try Files.write(Files.join(repo, path), text) }
    private func commits(of path: String) -> [String] { Git.run(repo, "log", "--format=%s", "--", path).lines }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try Config.set("notify.channels", ["sim"])
        let starter = Decide.starter
        Decide.starter = {}
        addTeardownBlock { Decide.starter = starter }
        for f in ["A.md", "NOTES.md"] { try write(f, "old\n") }
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: notes")
        for f in ["A.md", "NOTES.md"] { try write(f, "an hour of writing\n") }
    }

    private func until(_ what: String, _ ok: () throws -> Bool) throws {
        let end = Date().addingTimeInterval(15)
        while try !ok() {
            if Date() > end { throw StudioError.runtime("timeout: \(what)") }
            usleep(5_000)
        }
    }

    /// One run of the scheduler, with `meanwhile` while it works. It is over when this returns.
    private func whileRunning(_ w: Int, in s: Scheduler = Scheduler(maxParallel: 1), _ meanwhile: () throws -> Void) throws {
        try s.lock()
        defer { s.unlock() }
        try s.recover()
        XCTAssertEqual(try s.tick(), [w])
        do { try meanwhile() } catch { XCTFail("\(error)") }
        for n in ["go", "go.1", "go.2", "go.3"] { try Files.write(at(n), "") }
        s.waitAll()
    }

    /// From now on the project check number n says so (`checking.n`), waits for `go.n` and passes if `passes` (shell) says so.
    private func slowChecks(passes: String = "true") throws {
        let n = at("n"), cmd = "i=$(cat '\(n)' 2>/dev/null || echo 0); i=$((i+1)); echo $i > '\(n)'; touch '\(at("checking."))'$i; "
            + "while [ ! -e '\(at("go."))'$i ]; do sleep 0.02; done; \(passes)"
        try Config.set("workflow.checks", "")
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", (["checks": [["name": "unit", "cmd": ["/bin/sh", "-c", J(cmd)], "timeout": 20]]] as JSON).dump(), slug)
    }
    private func check(_ n: Int) throws { try until("check \(n)") { Files.exists(at("checking.\(n)")) } }
    private func checks() -> Int { Files.read(at("n"))?.trimmed.isEmpty == false ? Int(Files.read(at("n"))!.trimmed)! : 0 }

    /// Once `armed` exists, the next `git add` that reads `path` says so (`reading`) and waits for `go`: a large folder or a slow disk.
    private func slowRead(_ path: String) throws {
        checkedGit(repo, "config", "filter.slow.clean", "if [ -e '\(at("armed"))' ] && mkdir '\(at("reading"))' 2>/dev/null; then cat > '\(at("held"))'; "
            + "while [ ! -e '\(at("go"))' ]; do sleep 0.02; done; cat '\(at("held"))'; else cat; fi")
        try write(".git/info/attributes", "\(path) filter=slow\n")
    }
    private func reading() throws { try until("the folder is read") { Files.exists(at("reading")) } }

    /// The checks count from 1 again, and none may go on yet.
    private func newChecks() { for f in ["n"] + (1...6).flatMap({ ["checking.\($0)", "go.\($0)"] }) { unlink(at(f)) } }
    private func openChecks() throws { for n in 1...6 { try Files.write(at("go.\(n)"), "") } }
    private func agents(taking s: Double) throws { try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": .double(s)], "codex": ["used_pct": 30, "delay_s": .double(s)]]) }
    private func state(_ w: Int) throws -> JSON { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str) ?? [:] }
    /// The item has come through its checks and QA. A simulated plan can still ask for a real device.
    private func assertThrough(_ w: Int, _ what: String, line: UInt = #line) throws {
        let row = try XCTUnwrap(DB.work(w))
        XCTAssertTrue(row["state"].s == "done" || row["blocker"].s.hasPrefix("verification needed"), "\(what): \(row["state"].s) \(row["blocker"].s) \(Activity.tail(w))", line: line)
    }

    private func smallFix(_ more: JSON = [:]) throws -> Int {
        try Projects.enqueue(slug, "fix", "Timer label wrong", payload: Config.merge(["pipeline": "small"], more))
    }

    // Paused, let go on and paused again while one agent worked: nobody took it for at work any more. What it wrote after that stayed when the
    // item was cancelled, or was committed as the owner's when it went on.
    func testWhatAnAgentWritesAfterItsItemWasPausedIsStillItsOwn() throws {
        for end in ["cancel", "resume"] {
            try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.8], "codex": ["used_pct": 30, "delay_s": 0.8]])
            let w = try smallFix()
            try whileRunning(w) {
                try until("an agent works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND state='running'", w) != nil }
                for a in ["pause", "resume", "pause"] { try Projects.setWorkState(w, a) }
                XCTAssertTrue(AppState.progress(try XCTUnwrap(DB.work(w))).contains("change files after that"))
                XCTAssertNil(file(fixed), "the agent has not written yet")
            }
            XCTAssertFalse(AppState.progress(try XCTUnwrap(DB.work(w))).contains("change files after that"))
            XCTAssertNotNil(file(fixed), "the agent ends its step")
            XCTAssertEqual(try DB.work(w)?["state"].s, "paused")
            try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
            try Projects.setWorkState(w, end)
            if end == "cancel" { XCTAssertNil(file(fixed), "left by the cancelled item"); continue }
            try Scheduler(maxParallel: 1).drain()
            XCTAssertEqual(commits(of: fixed), ["fix: Timer label wrong"], Activity.tail(w))
        }
        XCTAssertEqual(file("NOTES.md"), "an hour of writing\n")
    }

    // The studio writes the report of a research itself, after its agent has ended: it is no file of the owner's, whenever the work is stopped.
    func testTheReportsOfAPausedResearchAreTheStudios() throws {
        try Config.set("research_parallel", 1)
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.5], "codex": ["used_pct": 30, "delay_s": 0.5]])
        let w = try Projects.enqueue(slug, "product", "Pomodoro timer"), reports = Files.join(repo, "docs/research")
        try whileRunning(w) {
            try until("the second agent works") { try DB.q("SELECT 1 FROM steps WHERE work_id=?", w).count == 2 }
            for a in ["pause", "resume", "pause"] { try Projects.setWorkState(w, a) }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: reports), ["work-\(w)-0.md"])
        try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
        try Projects.setWorkState(w, "resume")
        try Scheduler(maxParallel: 1).drain()
        for i in 0..<2 { XCTAssertTrue(commits(of: "docs/research/work-\(w)-\(i).md").allSatisfy { $0.hasPrefix("docs: market research") }, "\(commits(of: "docs/research"))") }
        XCTAssertEqual(commits(of: "docs/research").count, 1)
    }

    // The studio starts again after a crash, and the item is stopped while its new run still looks at the folder. What nothing tells apart
    // counted as the agent's from then on: a cancel undid all that the owner had written since the crash.
    func testAStopWhileARunAfterACrashSetsUpUndoesNothingOfTheOwners() throws {
        for (n, stops) in [["cancel"], ["pause", "resume"], ["pause"]].enumerated() {
            for f in ["armed", "reading", "go"] { try? FileManager.default.removeItem(atPath: at(f)) }
            try slowRead("NOTES.md")
            let w = try Projects.enqueue(slug, "feature", "Add a timer")
            try OwnerEdits.begin(p, work: w)
            try Workflow.save(w, "build", ["work_id": .int(w), "project": J(slug)])
            try DB.workSet(w, ["state": "running"])
            try write("App/Half.swift", "agent \(n)\n")                                // cut off here
            try write("Docs.md", "owner \(n)\n"); checkedGit(repo, "add", "Docs.md"); checkedGit(repo, "commit", "-qm", "owner: docs")
            try write("NOTES.md", "a week of writing \(n)\n"); try write("App/ByHand.swift", "a month of work \(n)\n")
            try Files.write(at("armed"), "")
            try whileRunning(w) {
                try reading()
                for a in stops { try Projects.setWorkState(w, a) }
            }
            if stops == ["pause"] { try Projects.setWorkState(w, "cancel") }
            XCTAssertEqual(["NOTES.md", "App/ByHand.swift"].map { file($0) }, ["a week of writing \(n)\n", "a month of work \(n)\n"], "\(stops): \(Activity.tail(w))")
        }
    }

    // An item that was paused and resumed waits in the queue again, while its run goes on. To pause everything or the app later in that run did
    // not give the folder back: a cancel undid what the owner had written since.
    func testPausingEverythingLaterInARunGivesTheFolderBackToo() throws {
        let stops: [(String, (Bool) throws -> Void)] = [("everything", { try Projects.pauseAll($0) }), ("the app", { [slug] in try Projects.setProjectState(slug, $0 ? "paused" : "active") })]
        for (what, pause) in stops {
            for f in ["n", "checking.1", "checking.2", "go.1", "go.2", "go.3"] { unlink(at(f)) }
            try slowChecks(passes: "[ $i -gt 1 ]")
            let w = try smallFix()
            try whileRunning(w) {
                try check(1)
                try Projects.setWorkState(w, "pause"); try Projects.setWorkState(w, "resume")
                try Files.write(at("go.1"), "")
                try check(2)
                try pause(true)
                try write("NOTES.md", "after the stop\n"); try write("App/New.swift", "owner\n")
            }
            try pause(false)
            try Projects.setWorkState(w, "cancel")
            XCTAssertEqual(["NOTES.md", "App/New.swift", fixed].map { file($0) }, ["after the stop\n", "owner\n", nil], "\(what): \(Activity.tail(w))")
        }
    }

    // A run ends by itself, for want of quota, and saves a large folder. The owner cancels the item meanwhile and goes on writing: what they
    // wrote was saved as the agent's and undone.
    func testAStopWhileTheEndOfARunIsSavedKeepsWhatFollowsIt() throws {
        try slowRead("A.md")
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        let s = Scheduler(maxParallel: 1) { [self] _ in
            try OwnerEdits.turn(p, work: w) { try write("App/Half.swift", "agent\n") }
            try Files.write(at("armed"), "")
            throw StudioError.waitForQuota(until: 0, reason: "no eligible provider")
        }
        try whileRunning(w, in: s) {
            try reading()
            try Projects.setWorkState(w, "cancel")
            try write("NOTES.md", "after the stop\n")
        }
        XCTAssertEqual(["NOTES.md", "App/Half.swift"].map { file($0) }, ["after the stop\n", nil], Activity.tail(w))
    }

    // Stopped during the check to correct the agent's fix, and let go on before or after the check had ended. The file is the owner's then. So
    // there was nothing to commit and the item was done, with its fix in no commit and the correction never checked, or it was all built once
    // more. And QA was not shown the files that the owner had corrected.
    func testAFixThatItsOwnerCorrectsIsCheckedCommittedAndReviewed() throws {
        for (n, (all, during, again)) in [(true, true, false), (false, true, false), (true, false, false), (true, false, true)].enumerated() {
            for f in ["n", "checking.1", "checking.2", "checking.3", "go.1", "go.2", "go.3"] { unlink(at(f)) }
            try slowChecks()
            try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.5], "codex": ["used_pct": 30, "delay_s": 0.5]])
            let w = try smallFix(["acceptance": ["The label says Start"]]), corrected = all ? fixed : "App/Timer\(n).swift", what = "\(all) \(during) \(again)"
            try whileRunning(w) {
                try until("an agent works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND state='running'", w) != nil }
                if !all { try write(corrected, "agent\n") }
                try check(1)
                try Projects.setWorkState(w, "pause")
                if during { try write(corrected, "by the owner \(n)\n"); try Projects.setWorkState(w, "resume") }
            }
            if !during {
                try write(corrected, "by the owner \(n)\n"); try Projects.setWorkState(w, "resume")
                if again {                                                                 // stopped once more before that is committed
                    unlink(at("go.2"))
                    try whileRunning(w) { try check(2); try Projects.setWorkState(w, "pause") }
                    try Projects.setWorkState(w, "resume")
                }
                try Scheduler(maxParallel: 1).drain()
            }
            XCTAssertEqual(checks(), again ? 3 : 2, "\(what): the correction has to be checked")
            XCTAssertEqual(try DB.q("SELECT 1 FROM steps WHERE work_id=? AND node IN ('quick_fix','build')", w).count, 1, what)
            XCTAssertEqual(file(corrected), "by the owner \(n)\n", what)
            XCTAssertTrue(try XCTUnwrap(commits(of: corrected).first).hasPrefix("chore: uncommitted changes found before studio work #\(w)"), what)
            XCTAssertFalse(Git.changed(repo).contains(corrected), what)
            XCTAssertEqual(Git.run(repo, "for-each-ref", "refs/studio-taken"), "", what)
            // QA is told to review what follows `base`
            let st = try state(w)
            XCTAssertTrue(Set(Git.differ(repo, st["base"].s, st["candidate_sha"].s)).isSuperset(of: [fixed, corrected]), "\(what): \(Activity.tail(w))")
        }
    }

    // The owner commits what the agent of a paused item has changed, as it is or corrected. With nothing left to commit, a small fix was built
    // once more from the start, and a debug round counted as one that changed nothing: the item was given up with its fix in the branch.
    func testAFixThatItsOwnerCommitsIsCheckedAndReviewed() throws {
        for (node, corrected, during) in [("quick_fix", true, false), ("quick_fix", false, false), ("quick_fix", false, true), ("debug", false, false)] {
            newChecks()
            let debug = node == "debug", path = "docs/sim/\(node).md", what = "\(node) \(corrected) \(during)"
            try slowChecks(passes: debug ? "[ $i -gt 1 ]" : "true")
            if debug { try Files.write(at("go.1"), "") }
            let w = try smallFix(debug ? ["pipeline": "full"] : ["acceptance": ["The label says Start"]])      // with criteria a small fix gets a review too
            func commit() throws {
                if corrected { try write(path, "by the owner\n") }
                checkedGit(repo, "add", path); checkedGit(repo, "commit", "-qm", "owner: \(what)")
                try Projects.setWorkState(w, "resume")
            }
            try whileRunning(w) {
                try check(debug ? 2 : 1); try Projects.setWorkState(w, "pause")
                if during { try commit() }
            }
            try openChecks()
            if !during { try commit() }
            try Scheduler(maxParallel: 1).drain()
            try assertThrough(w, what)
            XCTAssertEqual(checks(), debug ? 4 : during ? 1 : 2, what)
            XCTAssertEqual(try DB.q("SELECT 1 FROM steps WHERE work_id=? AND node IN ('quick_fix','build')", w).count, 1, what)
            XCTAssertEqual(commits(of: path).first, "owner: \(what)")
            XCTAssertEqual(file("NOTES.md"), "an hour of writing\n", what)
            XCTAssertEqual(Git.run(repo, "for-each-ref", "refs/studio-taken"), "", what)
            let st = try state(w)
            XCTAssertTrue(Git.differ(repo, st["base"].s, st["candidate_sha"].s).contains(path), "\(what): \(Activity.tail(w))")
        }
    }

    // The owner throws away what the agents did, before or after the studio has committed it. The item was done without any fix, or its small fix
    // became a whole build. Now the agent does the step again.
    func testAStepWhoseChangesItsOwnerThrowsAwayIsDoneAgain() throws {
        enum When { case atThePause, duringTheCheck, afterACorrection, whileTheAgentWorked, afterTheCommit }
        let cases: [(String, When, String?)] = [("quick_fix", .atThePause, "mine"), ("quick_fix", .atThePause, "committed"), ("quick_fix", .duringTheCheck, "mine"),
                                                ("quick_fix", .afterACorrection, "mine"), ("build", .whileTheAgentWorked, nil), ("debug", .duringTheCheck, nil), ("build", .afterTheCommit, nil)]
        for (n, (node, when, back)) in cases.enumerated() {
            newChecks()
            let path = "docs/sim/\(node).md", what = "\(node) \(when) \(back ?? "")", small = node == "quick_fix", last = node == "debug" ? 2 : 1
            unlink(Files.join(repo, path))
            if small { try write(path, "committed \(n)\n") }
            checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: \(n)", "--allow-empty")
            if small { try write(path, "mine \(n)\n") }
            try slowChecks(passes: node == "debug" ? "[ $i -gt 1 ]" : "true")
            if node == "debug" { try Files.write(at("go.1"), "") }
            let w = try smallFix(["pipeline": small ? "small" : "full"])
            func throwAway() throws {
                XCTAssertNotNil(file(path), what)
                if when == .afterTheCommit { checkedGit(repo, "reset", "-q", "--hard", "HEAD~1") } else if let back { try write(path, "\(back) \(n)\n") } else { unlink(Files.join(repo, path)) }
                try Projects.setWorkState(w, "resume")
            }
            if when == .whileTheAgentWorked { try agents(taking: 0.5) }
            try whileRunning(w) {
                if when == .whileTheAgentWorked { try until("an agent works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND state='running'", w) != nil } } else { try check(last) }
                try Projects.setWorkState(w, "pause")
                if when == .duringTheCheck { try throwAway(); try openChecks() }
            }
            try agents(taking: 0)
            if when == .afterACorrection {
                try write(path, "by the owner \(n)\n"); try Projects.setWorkState(w, "resume"); unlink(at("go.2"))
                try whileRunning(w) { try check(2); try Projects.setWorkState(w, "pause") }
            }
            try openChecks()
            if when != .duringTheCheck { try throwAway() }
            try Scheduler(maxParallel: 1).drain()
            try assertThrough(w, what)
            XCTAssertEqual(try DB.q("SELECT 1 FROM steps WHERE work_id=? AND node=?", w, node).count, 2, "\(what): \(Activity.tail(w))")
            XCTAssertTrue(Git.run(repo, "show", "HEAD:\(path)").contains("\(node) by"), "\(what): \(Activity.tail(w))")
            if small { XCTAssertNil(try DB.one("SELECT 1 FROM steps WHERE work_id=? AND node='build'", w), what) }
        }
    }

    // The owner corrects what the studio has committed already, while its checks or QA are stopped. The check passed on files that no commit
    // had, QA had judged the older ones, and the item was done with the branch as broken as before.
    func testWhatItsOwnerCorrectsAfterTheStudiosCommitIsCheckedCommittedAndReviewed() throws {
        for (n, (node, during, commits)) in [("verify", true, false), ("verify", false, false), ("verify", false, true), ("qa", false, false), ("qa", false, true)].enumerated() {
            newChecks()
            let small = node == "qa", path = small ? fixed : "docs/sim/build.md", what = "\(node) \(during) \(commits)", theirs = "by the owner \(n)"
            try slowChecks(passes: small ? "true" : "grep -q 'by the owner \(n)' docs/sim/build.md")           // the build is broken until they repair it
            let w = try small ? smallFix(["acceptance": ["The label says Start"]]) : smallFix(["pipeline": "full"])
            func correct() throws {
                try write(path, theirs + "\n")
                if commits { checkedGit(repo, "add", path); checkedGit(repo, "commit", "-qm", "owner: \(what)") }
                try Projects.setWorkState(w, "resume")
            }
            if small { try openChecks(); try agents(taking: 0.5) }
            try whileRunning(w) {
                if small { try until("QA works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND node='qa' AND state='running'", w) != nil } } else { try check(1) }
                try Projects.setWorkState(w, "pause")
                if during { try correct(); try openChecks() }
            }
            try agents(taking: 0)
            try openChecks()
            if !during { try correct() }
            try Scheduler(maxParallel: 1).drain()
            try assertThrough(w, what)
            XCTAssertEqual(checks(), 2, "\(what): what the owner has changed has to be checked, once")
            XCTAssertEqual(Git.run(repo, "show", "HEAD:\(path)"), theirs, what)
            XCTAssertFalse(Git.changed(repo).contains(path), what)
            XCTAssertEqual(try DB.q("SELECT 1 FROM steps WHERE work_id=? AND node='qa'", w).count, small ? 2 : 1, "\(what): \(Activity.tail(w))")
            XCTAssertNil(try DB.one("SELECT 1 FROM steps WHERE work_id=? AND node='debug'", w), what)
            let st = try state(w)
            XCTAssertEqual(Git.run(repo, "show", "\(st["candidate_sha"].s):\(path)"), theirs, "\(what): QA has not seen it")
            XCTAssertTrue(Git.differ(repo, st["base"].s, st["candidate_sha"].s).contains(path), what)
        }
    }

    // While an item waits, another one changes the same files, or the owner does before they answer that it works. Neither sends it through its
    // checks and QA once more, nor asks its owner again.
    func testWhatOthersCommitMeanwhileIsNotTheOwnersCorrection() throws {
        newChecks()
        try slowChecks(); try openChecks()
        let path = "docs/sim/build.md", qa = { (w: Int) in try DB.q("SELECT 1 FROM steps WHERE work_id=? AND node='qa'", w).count }
        let a = try smallFix(["pipeline": "full", "acceptance": ["A system alarm rings at the set time on an iPhone"]])
        try agents(taking: 0.5)
        try whileRunning(a) {
            try until("QA works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND node='qa' AND state='running'", a) != nil }
            try Projects.setWorkState(a, "pause")
        }
        try agents(taking: 0)
        let b = try Projects.enqueue(slug, "feature", "Add a timer")
        try Scheduler(maxParallel: 1).drain()
        try assertThrough(b, "the other item")
        XCTAssertEqual(commits(of: path), ["feat: Add a timer", "fix: Timer label wrong"])
        XCTAssertEqual(checks(), 2)
        try Projects.setWorkState(a, "resume")
        try Scheduler(maxParallel: 1).drain()
        XCTAssertTrue(try XCTUnwrap(DB.work(a))["blocker"].s.hasPrefix("verification needed"), Activity.tail(a))
        XCTAssertEqual([checks(), try qa(a)], [2, 1], Activity.tail(a))

        try write(path, "tuned by the owner\n"); checkedGit(repo, "commit", "-qm", "owner: tuned", path)
        try Workflow.ownerVerification(a, passed: true, actor: "owner")
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(try DB.work(a)?["state"].s, "done", Activity.tail(a))
        XCTAssertEqual([checks(), try qa(a)], [2, 1], Activity.tail(a))
    }

    // A fix that failed its check stays uncommitted for the next round. When it passes after all, it was in no commit, or in the one of QA's tests.
    func testAFixThatPassesOnlyAtTheNextCheckIsCommitted() throws {
        try DB.kvSet("sim_checks", ["fail", "fail", "pass"])
        let w = try smallFix(["pipeline": "full"])
        try Scheduler(maxParallel: 1).drain()
        try assertThrough(w, "flaky")
        XCTAssertEqual(commits(of: "docs/sim/debug.md"), ["fix: Timer label wrong"], Activity.tail(w))
    }

    // Reading a large folder takes a while. When the owner stopped the item in that time, what they wrote next was in the studio's commit, or was
    // undone together with a failed fix.
    func testAStopWhileTheStudioCommitsOrUndoesKeepsWhatFollowsIt() throws {
        try Config.set("small_fix.fails_to_escalate", 1)
        for passes in [true, false] {
            newChecks()
            for f in ["armed", "reading", "go"] { try? FileManager.default.removeItem(atPath: at(f)) }
            try slowRead("A.md")
            try slowChecks(passes: "\(passes)")
            let w = try smallFix()
            try whileRunning(w) {
                try check(1)
                try write("A.md", "an hour of writing, and more \(passes)\n")
                try Files.write(at("armed"), ""); try Files.write(at("go.1"), "")
                try reading()
                try Projects.setWorkState(w, "pause")
                try write("NOTES.md", "after the stop \(passes)\n"); try write("App/New.swift", "owner \(passes)\n")
            }
            XCTAssertEqual(["NOTES.md", "App/New.swift"].map { file($0) }, ["after the stop \(passes)\n", "owner \(passes)\n"], Activity.tail(w))
            XCTAssertEqual(commits(of: "App/New.swift"), [], "passes \(passes)")
            XCTAssertEqual(Git.run(repo, "diff", "--cached", "--name-only"), "", "the studio leaves nothing staged")
            try Projects.setWorkState(w, "cancel")
            XCTAssertEqual(["NOTES.md", "App/New.swift", fixed].map { file($0) }, ["after the stop \(passes)\n", "owner \(passes)\n", nil], Activity.tail(w))
            unlink(Files.join(repo, "App/New.swift"))
        }
    }

    // An app with two checks: the second one still started after a stop in the first, and its result was thrown away.
    func testNoFurtherCheckStartsAfterAStop() throws {
        try Config.set("workflow.checks", "")
        let first = "touch '\(at("checking.1"))'; while [ ! -e '\(at("go"))' ]; do sleep 0.02; done", second = "touch '\(at("checking.2"))'"
        try DB.x("UPDATE projects SET policy=? WHERE slug=?",
                 (["checks": .array([("lint", first), ("unit", second)].map { ["name": J($0.0), "cmd": ["/bin/sh", "-c", J($0.1)], "timeout": 20] })] as JSON).dump(), slug)
        let w = try smallFix()
        try whileRunning(w) { try check(1); try Projects.setWorkState(w, "pause") }
        XCTAssertFalse(Files.exists(at("checking.2")))
        try Projects.setWorkState(w, "resume")
        try Scheduler(maxParallel: 1).drain()
        XCTAssertTrue(Files.exists(at("checking.2")))
        XCTAssertEqual(commits(of: fixed), ["fix: Timer label wrong"], Activity.tail(w))
    }

    // What an agent wrote where it may not was put back by the studio. After a stop that looked like a correction by the owner.
    func testWhatTheStudioPutsBackIsNoCorrectionByTheOwner() throws {
        let w = try smallFix()
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.5, "data": ["quick_fix": ["files_changed": []]]], "codex": ["used_pct": 30, "delay_s": 0.5, "data": ["quick_fix": ["files_changed": []]]]])
        try whileRunning(w) {
            try until("an agent works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND state='running'", w) != nil }
            try write("Elsewhere.txt", "agent\n")
            for a in ["pause", "resume"] { try Projects.setWorkState(w, a) }
        }
        XCTAssertNil(file("Elsewhere.txt"))
        XCTAssertTrue(Activity.tail(w).contains("no change to verify"), Activity.tail(w))
    }

    // An item paused while its agent worked still ran the project's checks, for minutes, and let the next provider take its task over.
    func testAPausedItemStartsNoCheckAndNoOtherAgent() throws {
        try slowChecks()
        for fails in [0, 1] {
            try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.8, "fail_times": .int(fails)], "codex": ["used_pct": 30, "delay_s": 0.8, "fail_times": .int(fails)]])
            let w = try smallFix()
            try whileRunning(w) {
                try until("an agent works") { try DB.one("SELECT 1 FROM steps WHERE work_id=? AND state='running'", w) != nil }
                try Projects.setWorkState(w, "pause")
            }
            XCTAssertEqual(try DB.q("SELECT 1 FROM steps WHERE work_id=?", w).count, 1, Activity.tail(w))
            XCTAssertEqual(checks(), 0)
            XCTAssertEqual(try DB.work(w)?["state"].s, "paused")
            try Projects.setWorkState(w, "cancel")
        }
    }

    // A comma too many in config.json during a run: from the next step on every setting had its default value, so an agent of a provider that
    // the owner had switched off took over.
    func testARunStopsBeforeItsNextStepOnceTheSettingsAreDamaged() throws {
        try Config.set("providers.claude.enabled", false)
        let f = Files.join(Config.home(), "config.json"), good = try XCTUnwrap(Files.read(f))
        try slowChecks()
        let w = try smallFix(["acceptance": ["The label says Start"]])
        try whileRunning(w) {
            try check(1)
            try Files.write(f, good + "}")
            let said = try AppState.diagnose(w)["verdict"].strings.joined(separator: " ")
            XCTAssertTrue(said.contains("is not valid JSON"), said)
            XCTAssertTrue(try Decide.statusLine().contains("is not valid JSON"))
        }
        XCTAssertEqual(try AppState.diagnose(w)["verdict"].strings.count, 1, "it also says that the work can start")
        XCTAssertEqual(try DB.q("SELECT node, provider FROM steps WHERE work_id=?", w).map { "\($0["node"].s):\($0["provider"].s)" }, ["quick_fix:codex"])
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        try Files.write(f, good)
        try Scheduler(maxParallel: 1).drain()                                            // it goes on by itself once the file is right
        XCTAssertEqual(commits(of: fixed), ["fix: Timer label wrong"], Activity.tail(w))
    }

    // git ignores a file that the work started from, and it goes away while git reads the folder: looking again asked for the same file.
    func testAnIgnoredFileThatGoesAwayIsNotAskedForAgain() throws {
        try write("Secret.txt", "x\n")
        let start = try Git.snapshot(repo, "start", Git.tree(repo))
        try write(".gitignore", "Secret.txt\n")
        checkedGit(repo, "config", "filter.gone.clean", "cat > /dev/null; rm -f '\(Files.join(repo, "Secret.txt"))'; exit 1")
        checkedGit(repo, "config", "filter.gone.required", "true")
        try write(".git/info/attributes", "Secret.txt filter=gone\n")
        XCTAssertFalse(Git.run(repo, "ls-tree", "--name-only", try Git.tree(repo, since: start)).lines.contains("Secret.txt"))
        XCTAssertNil(file("Secret.txt"))
    }

    // While the Mac sleeps, the wait for the next renewal stands still. The lease of the running work had run out by the time it woke, and for
    // up to ten minutes a sync could move the branch under its agent.
    func testTheLeaseIsRenewedSoonAfterTheMacHasSlept() throws {
        let renewed = DispatchSemaphore(value: 0), asleep = Locked(0.0), w = try Projects.enqueue(slug, "feature", "Add a timer")
        let s = Scheduler(maxParallel: 1) { _ in
            asleep.v = 3600
            XCTAssertEqual(renewed.wait(timeout: .now() + 8), .success)
        }
        s.clock = { now() + asleep.v }
        s.didRenewLease = { renewed.signal() }
        XCTAssertEqual(try s.tick(wait: true), [w])
    }
}
