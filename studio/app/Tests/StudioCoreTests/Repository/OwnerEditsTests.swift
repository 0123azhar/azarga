// What the owner has not committed in a folder they share with the studio stays theirs while work runs.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class OwnerEditsTests: WorkflowBase {
    var repo: String { p["workdir"].s }
    func file(_ path: String) -> String? { Files.read(Files.join(repo, path)) }
    func subjects() -> [String] { Git.run(repo, "log", "--format=%s").lines }
    func write(_ path: String, _ text: String) throws { try Files.write(Files.join(repo, path), text) }
    /// What the studio remembers of items that have stopped half-way.
    func refs() -> [String] { Git.run(repo, "for-each-ref", "--format=%(refname)", "refs/studio-start", "refs/studio-left", "refs/studio-doubt", "refs/studio-taken").lines }
    func state(_ w: Int) throws -> JSON { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str) ?? [:] }

    /// An app made with `studio new` is worked on in the owner's own folder. They have changed a file, added one and deleted one.
    override func setUpWithError() throws {
        try super.setUpWithError()
        try Config.set("notify.channels", ["sim"])
        try Files.write(Files.join(repo, "NOTES.md"), "old\n")
        try Files.write(Files.join(repo, "gone.txt"), "x\n")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: notes")
        try Files.write(Files.join(repo, "NOTES.md"), "an hour of writing\n")
        try Files.write(Files.join(repo, "App/Mine.swift"), "let mine = 1\n")
        try FileManager.default.removeItem(atPath: Files.join(repo, "gone.txt"))
    }

    /// One run of the scheduler, with `step` in place of the workflow.
    func run(_ step: @escaping () throws -> Void) throws {
        for w in try DB.q("SELECT id FROM work WHERE state NOT IN ('done','cancelled')") { try DB.workSet(w["id"].int, ["state": "queued", "not_before": 0]) }
        XCTAssertEqual(try Scheduler(maxParallel: 1) { _ in try step() }.tick(wait: true).count, 1)
    }
    let noQuota = StudioError.waitForQuota(until: 0, reason: "no eligible provider")

    func assertOwnersFilesStand(line: UInt = #line) {
        XCTAssertEqual(file("NOTES.md"), "an hour of writing\n", line: line)
        XCTAssertEqual(file("App/Mine.swift"), "let mine = 1\n", line: line)
        XCTAssertNil(file("gone.txt"), line: line)
    }

    // The builder may not write NOTES.md, so the studio took the owner's change to it for the builder's and undid it for good.
    func testUncommittedEditsSurviveAWorkItemAsACommitOfTheirOwn() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try Scheduler(maxParallel: 1).drain()
        XCTAssertNotNil(file("docs/sim/build.md"), "the builder did not run")
        assertOwnersFilesStand()
        XCTAssertEqual(Git.changed(repo), [])
        let commits = subjects(), mine = try XCTUnwrap(commits.firstIndex { $0.hasPrefix("chore: uncommitted changes found before studio work #\(w)") }, "\(commits)")
        XCTAssertEqual(commits[mine + 1], "owner: notes")
        XCTAssertEqual(Set(Git.run(repo, "show", "--format=", "--name-only", "HEAD~\(mine)").lines), ["NOTES.md", "App/Mine.swift", "gone.txt"])
        for studio in 0..<mine { XCTAssertFalse(Git.run(repo, "show", "--format=", "--name-only", "HEAD~\(studio)").contains("NOTES.md"), commits[studio]) }
        try assertQASees(w, "docs/sim/build.md", not: "NOTES.md")
    }

    func testABlockedBuilderIsUndoneAndTheOwnersEditsStayUncommitted() throws {
        try DB.kvSet("sim", ["claude": ["data": ["build": ["status": "blocked", "blocked_reason": "no key"]]], "codex": ["data": ["build": ["status": "blocked", "blocked_reason": "no key"]]]])
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), before = Set(Git.changed(repo))
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(try DB.work(w)!["blocker"].s, "no key")
        assertOwnersFilesStand()
        XCTAssertNil(file("docs/sim/build.md"))
        XCTAssertEqual(Set(Git.changed(repo)), before)
        XCTAssertFalse(subjects().contains { $0.hasPrefix("chore: uncommitted") })
    }

    // An agent can also write where the owner was working. Undoing that gives back the owner's version, not the committed one.
    func testUndoGoesBackToWhatTheRunFoundAndKeepsWhatItUndoes() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), all = "refs/studio-undone/\(slug)/"
        for i in 10..<35 { checkedGit(repo, "update-ref", all + "20200101-0000\(i)-000-aaaa", "HEAD") }          // from earlier runs
        try OwnerEdits.begin(p, work: w)
        XCTAssertEqual(try OwnerEdits.changed(p, work: w), [])
        for f in ["NOTES.md", "App/Mine.swift", "gone.txt", "new file.txt"] { try Files.write(Files.join(repo, f), "agent\n") }
        let changed = try OwnerEdits.changed(p, work: w)
        XCTAssertEqual(Set(changed), ["NOTES.md", "App/Mine.swift", "gone.txt", "new file.txt"])
        try OwnerEdits.undo(p, changed, work: w)
        assertOwnersFilesStand()
        XCTAssertNil(file("new file.txt"))
        XCTAssertEqual(try OwnerEdits.changed(p, work: w), [])
        let undone = Git.run(repo, "for-each-ref", "--sort=-refname", "--format=%(objectname)", all).lines
        XCTAssertEqual(undone.count, OwnerEdits.keepUndone)
        XCTAssertEqual(Git.run(repo, "show", undone[0] + ":new file.txt"), "agent")
        XCTAssertTrue(Activity.tail(w).contains(undone[0].prefix(7)), Activity.tail(w))
        checkedGit(tmp, "init", "-q", Files.join(repo, "nested"))             // git cannot save a repository without a commit
        try Files.write(Files.join(repo, "NOTES.md"), "agent\n")
        XCTAssertThrowsError(try OwnerEdits.undo(p, ["NOTES.md"], work: w)) { XCTAssertTrue("\($0)".contains("were not undone"), "\($0)") }
        XCTAssertEqual(file("NOTES.md"), "agent\n")
    }

    // With edits of the owner's in the folder, a fix that changed nothing looked like a change: it was checked, committed and done.
    func testAFixThatChangesNothingIsNotTakenForAChange() throws {
        try Config.set("small_fix.enabled", true)
        let nothing: JSON = ["data": ["quick_fix": ["files_changed": []]]]
        try DB.kvSet("sim", ["claude": nothing, "codex": nothing])
        let w = try Projects.enqueue(slug, "fix", "Timer label wrong")
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(try state(w)["quick_escalated"].s, "no change to verify")
        assertOwnersFilesStand()
    }

    // The run was cut off after its agent had finished and before the commit. The next run reuses the answer, so the change must count.
    func testAChangeFromARunThatWasCutOffIsCommitted() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try OwnerEdits.begin(p, work: w)
        _ = try Experts.dispatch(w, "build", "build", "Add a timer", "do it", Schemas.buildResult)
        XCTAssertNotNil(file("docs/sim/build.md"))
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(Git.changed(repo), [])
        assertOwnersFilesStand()
        try assertQASees(w, "docs/sim/build.md", not: "NOTES.md")
    }

    /// QA is told to review `git diff <base>..HEAD`.
    func assertQASees(_ w: Int, _ path: String, not other: String, line: UInt = #line) throws {
        let reviewed = Git.run(repo, "diff", "--name-only", "\(try state(w)["base"].s)..HEAD").lines
        XCTAssertTrue(reviewed.contains(path) && !reviewed.contains(other), "\(reviewed)", line: line)
    }

    // An agent that ran out of quota half-way: at the next run its own edits counted as the owner's. They stayed when it gave up, were
    // not part of what QA reviewed, and a repair that they had completed "changed no files".
    func testWorkThatStoppedHalfWayGoesOnWithItsOwnEdits() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in
            for f in ["App/Mine.swift", "App/Half.swift", "App/Taken.swift"] { try Files.write(Files.join(repo, f), "agent\n") }
            throw noQuota
        }
        XCTAssertEqual(try DB.work(w)!["state"].s, "waiting_quota")
        // while it waits, the owner edits a file of theirs, takes over one of the agent's and commits another
        try Files.write(Files.join(repo, "later.txt"), "owner\n")
        try Files.write(Files.join(repo, "App/Taken.swift"), "agent, then owner\n")
        try run { [self] in
            XCTAssertEqual(Set(try OwnerEdits.changed(p, work: w)), ["App/Mine.swift", "App/Half.swift"])
            throw noQuota
        }
        XCTAssertEqual(Activity.tail(w).components(separatedBy: "→ found").count, 3, Activity.tail(w))          // 3 files, then 5
        checkedGit(repo, "add", "App/Half.swift"); checkedGit(repo, "commit", "-qm", "owner: that part is good")
        try run { [self] in
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), ["App/Mine.swift"])
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)
            throw noQuota
        }
        assertOwnersFilesStand()
        XCTAssertEqual(["later.txt", "App/Taken.swift", "App/Half.swift"].map { file($0) }, ["owner\n", "agent, then owner\n", "agent\n"])
        XCTAssertEqual(Set(Git.changed(repo)), ["NOTES.md", "App/Mine.swift", "gone.txt", "later.txt", "App/Taken.swift"])
        try Scheduler(maxParallel: 1) { _ in throw self.noQuota }.tick(wait: true)
        XCTAssertEqual(Activity.tail(w).components(separatedBy: "→ found").count, 3, Activity.tail(w))          // nothing new to tell
    }

    // The same through the workflow: the first run fails after its agent has written, the second one finishes.
    func testWhatAnInterruptedBuilderWroteIsReviewedAndIsNotTheOwners() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        try DB.workSet(w, ["not_before": 0])
        try Scheduler(maxParallel: 1).drain()
        assertOwnersFilesStand()
        XCTAssertEqual(Git.changed(repo), [])
        try assertQASees(w, "App/Half.swift", not: "NOTES.md")
        XCTAssertEqual(Git.run(repo, "for-each-ref", "refs/studio-start", "refs/studio-left"), "")               // the work is done: nothing is left over
    }

    // The owner commits one of their files while an agent works. The rest of their edits must not turn into the agent's.
    func testACommitOfTheOwnersWhileAnAgentWorksLeavesTheirOtherEditsAlone() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try OwnerEdits.begin(p, work: w)
        for f in ["App/Timer.swift", "App/Mine.swift"] { try Files.write(Files.join(repo, f), "agent\n") }
        checkedGit(repo, "commit", "-qm", "owner: notes again", "NOTES.md")
        XCTAssertEqual(Set(try OwnerEdits.changed(p, work: w)), ["App/Timer.swift", "App/Mine.swift"])
        try Files.write(Files.join(repo, "NOTES.md"), "agent\n")
        XCTAssertEqual(Set(try OwnerEdits.changed(p, work: w)), ["App/Timer.swift", "App/Mine.swift", "NOTES.md"])
        try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)
        assertOwnersFilesStand()
        XCTAssertEqual(Set(Git.changed(repo)), ["App/Mine.swift", "gone.txt"])
    }

    // The owner takes a commit back to do it again, or commits a part of an edit. The files are as the item found them, so not the agent's.
    func testWhatTheOwnerUncommitsOrCommitsInPartStaysTheirs() throws {
        checkedGit(repo, "commit", "-qam", "owner: draft")                                                      // NOTES.md and gone.txt
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        checkedGit(repo, "reset", "-q", "--soft", "HEAD~1")
        try run { [self] in
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), ["App/Half.swift"])
            let part = Sh.run(["git", "-C", repo, "hash-object", "-w", "--stdin"], input: "let mine = 0\n").out.trimmed         // as with `git add -p`
            checkedGit(repo, "update-index", "--add", "--cacheinfo", "100644,\(part),App/Mine.swift")
            checkedGit(repo, "commit", "-qm", "owner: a part of it")
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), ["App/Half.swift"])
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)
        }
        assertOwnersFilesStand()
        XCTAssertEqual(Git.changed(repo), ["App/Mine.swift"])
    }

    // The studio commits, its agent goes on in the same files and stops half-way: what it did after the commit is still its own.
    func testTheStudiosOwnCommitsDoNotHideWhatFollowsThem() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), hook = Files.join(repo, ".git/hooks/pre-commit")
        func edit(_ text: String) throws { for f in ["App/Timer.swift", "NOTES.md"] { try Files.write(Files.join(repo, f), text) } }
        func commit() throws -> String? { var s: JSON = ["work_id": .int(w)]; return try Workflow.commit(p, &s, "build", ["provider": "sim"], "feat: timer") }
        try Files.write(hook, "#!/bin/sh\nexit 1\n")                       // the owner's edits get their commit, then the studio's is refused
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        try run { [self] in try edit("agent 1\n"); XCTAssertThrowsError(try commit()); throw noQuota }
        XCTAssertTrue(subjects()[0].hasPrefix("chore: uncommitted changes found before studio work #\(w)"), "\(subjects())")
        try FileManager.default.removeItem(atPath: hook)
        try run { [self] in
            XCTAssertEqual(Set(try OwnerEdits.changed(p, work: w)), ["App/Timer.swift", "NOTES.md"])
            try Files.write(Files.join(repo, "App/Extra.swift"), "agent 1\n")
            XCTAssertNotNil(try commit())                                    // nothing asks for the changes here: that would hide a start that lags behind
            try edit("agent 2\n")
            try FileManager.default.removeItem(atPath: Files.join(repo, "App/Extra.swift"))                      // as the item found it, but not a change less
            throw noQuota
        }
        try run { [self] in
            XCTAssertEqual(Set(try OwnerEdits.changed(p, work: w)), ["App/Timer.swift", "NOTES.md", "App/Extra.swift"])
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)
            XCTAssertEqual(["App/Timer.swift", "NOTES.md", "App/Extra.swift"].map { file($0) }, ["agent 1\n", "agent 1\n", "agent 1\n"])
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), [])
        }
        XCTAssertEqual(subjects().filter { $0.hasPrefix("chore: uncommitted") }.count, 1)
    }

    // A run that could not begin has left nothing, so what the folder holds then says nothing about the agents.
    func testARunThatCannotBeginKeepsWhatTheLastOneLeft() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        try Files.write(Files.join(repo, "later.txt"), "owner\n")
        let merging = Files.join(repo, ".git/MERGE_HEAD")
        try Files.write(merging, Git.run(repo, "rev-parse", "HEAD") + "\n")
        try run { XCTFail("must not start") }
        XCTAssertEqual(try DB.work(w)!["state"].s, "blocked")
        try FileManager.default.removeItem(atPath: merging)
        try run { [self] in XCTAssertEqual(try OwnerEdits.changed(p, work: w), ["App/Half.swift"]) }
    }

    // An item whose start cannot be looked up must not count as one without a start: then every file that is not committed is the agent's.
    func testNothingIsUndoneWhenTheStartCannotBeLookedUp() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try OwnerEdits.begin(p, work: w)
        try DB.x("ALTER TABLE work RENAME TO away")
        defer { _ = try? DB.x("ALTER TABLE away RENAME TO work") }
        XCTAssertThrowsError(try OwnerEdits.changed(p, work: w))
        XCTAssertThrowsError(try OwnerEdits.undo(p, ["NOTES.md"], work: w))
        assertOwnersFilesStand()
    }

    // Two researchers can end at the same moment. What one's undo took away was missing while git read the folder for the other, and the work
    // was blocked until its owner let it go on.
    func testAgentsThatEndTogetherDoNotStopEachOther() throws {
        let w = try Projects.enqueue(slug, "product", "Pomodoro timer")
        try OwnerEdits.begin(p, work: w)
        for i in 1...12 { try write("docs/sim/\(i).md", "agent\n") }
        try write("NOTES.md", "agent\n")
        let errors = Locked<[String]>([]), undone = Locked<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 4) { [self] _ in
            do {
                let mine = try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)
                undone.withValue { $0 += mine }
            } catch { errors.withValue { $0.append("\(error)") } }
        }
        XCTAssertEqual(errors.v, [])
        XCTAssertEqual(undone.v.sorted(), ((1...12).map { "docs/sim/\($0).md" } + ["NOTES.md"]).sorted(), "each file goes back once")
        assertOwnersFilesStand()
        XCTAssertEqual(try OwnerEdits.changed(p, work: w), [])
    }

    // An editor or an agent that is still at work replaces a file while git reads the folder: git gives up, but only for this once.
    func testAFolderThatChangesWhileItIsReadIsReadAgain() throws {
        let once = Files.join(tmp, "once")
        checkedGit(repo, "config", "filter.once.clean", "if [ -f '\(once)' ]; then cat; else touch '\(once)'; cat > /dev/null; exit 1; fi")
        checkedGit(repo, "config", "filter.once.required", "true")
        try write(".git/info/attributes", "NOTES.md filter=once\n")
        let tree = try Git.tree(repo)
        XCTAssertTrue(Files.exists(once), "the first look did not fail")
        XCTAssertEqual(Git.run(repo, "show", "\(tree):NOTES.md"), "an hour of writing")
    }

    // Nothing can tell later what was the agent's when git could not save what a run left. An undo must not take the owner's edits along.
    func testWhatCannotBeSavedAfterARunCountsAsTheOwners() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), nested = Files.join(repo, "nested")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); checkedGit(tmp, "init", "-q", nested); throw noQuota }
        XCTAssertTrue(Activity.tail(w).contains("cannot be saved, so from now on it counts as yours"), Activity.tail(w))
        try FileManager.default.removeItem(atPath: nested)
        try Files.write(Files.join(repo, "NOTES.md"), "fixed by hand\n")
        try run { [self] in XCTAssertEqual(try OwnerEdits.changed(p, work: w), []) }
    }

    // `studio restore back --data` gives the numbers of newer items out again, while the folder still has what the lost item left.
    func testAnItemWithAUsedNumberDoesNotTakeOverWhatTheOtherLeft() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        try DB.x("DELETE FROM work"); try DB.x("UPDATE sqlite_sequence SET seq=? WHERE name='work'", w - 1)
        XCTAssertEqual(try Projects.enqueue(slug, "feature", "Add a sound"), w)
        try run { [self] in XCTAssertEqual(try OwnerEdits.changed(p, work: w), []) }
    }

    // When the workflow has ended, blocked, what it left uncommitted is the owner's to judge: "I have fixed it" is about all of it.
    func testAnEndedWorkflowLeavesTheFolderToTheOwner() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in
            try Files.write(Files.join(repo, "App/Repair.swift"), "agent\n")
            try Workflow.save(w, "", ["work_id": .int(w), "project": J(slug), "blocked": "checks still failing"])
            throw StudioError.blocked("checks still failing")
        }
        XCTAssertFalse(try OwnerEdits.goesOn(p, work: w))
        try run { [self] in XCTAssertEqual(try OwnerEdits.changed(p, work: w), []) }
    }

    // In the studio's own copy of an app, the scheduler committed the half-finished edits to its branch before the next run.
    func testHalfFinishedEditsInTheStudiosCopyAreNotCommitted() throws {
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: all")
        XCTAssertTrue(try Sync.setShared(slug, false).0)
        p = try XCTUnwrap(DB.project(slug))
        let tip = Git.run(repo, "rev-parse", "HEAD"), w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        try run { [self] in
            XCTAssertEqual(Git.run(repo, "rev-parse", "HEAD"), tip)
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), ["App/Half.swift"])
            throw noQuota
        }
        let other = try Projects.enqueue(slug, "feature", "Add a sound")                                         // that one must not work on top of them
        try DB.workSet(w, ["state": "paused"])
        XCTAssertEqual(try Scheduler(maxParallel: 1) { [self] _ in XCTAssertEqual(Git.changed(repo), []) }.tick(wait: true), [other])
        XCTAssertTrue(subjects()[0].hasPrefix("chore(studio): keep uncommitted changes"), "\(subjects())")
    }

    // A cancelled item's failing fix stayed in the folder, and the app's next item committed it as the owner's and built on it.
    func testCancellingUndoesWhatTheAgentsHadNotFinished() throws {
        let before = Set(Git.changed(repo))
        // cancelled while its agent runs
        let w1 = try Projects.enqueue(slug, "feature", "One")
        try run { [self] in
            try OwnerEdits.turn(p, work: w1) {
                try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); try Files.write(Files.join(repo, "NOTES.md"), "agent\n")
                XCTAssertEqual(try Projects.setWorkState(w1, "cancel"), "cancelled")
                XCTAssertNotNil(file("App/Half.swift"), "not under a running agent")
                throw StudioError.cancelled
            }
        }
        assertOwnersFilesStand()
        XCTAssertEqual(Set(Git.changed(repo)), before)
        let log = Files.read(Activity.path(w1)) ?? "", kept = try XCTUnwrap(Rx("still in commit ([0-9a-f]+)").first(log)?[1], log)
        XCTAssertEqual(Git.run(repo, "show", "\(kept):App/Half.swift"), "agent")
        // cancelled after it had stopped half-way; the owner has gone on writing since
        let w2 = try Projects.enqueue(slug, "feature", "Two")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        try Files.write(Files.join(repo, "App/Mine.swift"), "let mine = 2\n")
        XCTAssertTrue(try DB.leaseAcquire("repo:\(slug)", "sync:1"))                                              // something else is at work in the folder
        try Projects.setWorkState(w2, "cancel")
        XCTAssertNotNil(file("App/Half.swift"))
        try DB.leaseRelease("repo:\(slug)", "sync:1")
        let w3 = try Projects.enqueue(slug, "feature", "Three")                                                    // then the next item does it
        XCTAssertEqual(try Scheduler(maxParallel: 1) { [self] _ in XCTAssertNil(file("App/Half.swift")) }.tick(wait: true), [w3])
        XCTAssertEqual(file("App/Mine.swift"), "let mine = 2\n")
        XCTAssertEqual(Set(Git.changed(repo)), before)
        XCTAssertFalse(Git.run(repo, "for-each-ref", "--format=%(refname:lstrip=3)", "refs/studio-left", "refs/studio-start").lines.contains { !$0.hasPrefix("\(w3)-") })
    }

    // Those of an item that may still go on stay, but the commit called them the owner's.
    func testTheCommitSaysWhoseUnfinishedEditsItHolds() throws {
        let w1 = try Projects.enqueue(slug, "feature", "One")
        try run { [self] in try Files.write(Files.join(repo, "App/Half.swift"), "agent\n"); throw noQuota }
        try DB.workSet(w1, ["state": "paused"])
        let w2 = try Projects.enqueue(slug, "feature", "Two")
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(try DB.work(w2)!["state"].s, "done")
        XCTAssertTrue(subjects().contains("chore: uncommitted changes found before studio work #\(w2) (4 files; 1 left by unfinished work #\(w1))"), "\(subjects())")
    }

    // The Mac restarted while an agent worked and the owner went on in the folder. When the item was cancelled, or went on and gave up, all
    // that had changed since its start was undone, their work of days included.
    func testAnUndoAfterARunThatWasCutOffLeavesWhatMayBeTheOwners() throws {
        func cutOff() throws -> Int {
            for f in ["App/ByHand.swift", "App/Half.swift"] { unlink(Files.join(repo, f)) }
            try write("NOTES.md", "an hour of writing\n")
            let w = try Projects.enqueue(slug, "feature", "Add a timer")
            try DB.workSet(w, ["state": "running"])
            try OwnerEdits.begin(p, work: w)
            try write("App/Half.swift", "agent\n")                                                                 // here the run is gone
            try write("App/ByHand.swift", "a week of work\n"); try write("NOTES.md", "a week of writing\n")
            return w
        }
        func assertAllStands(_ what: String, line: UInt = #line) {
            XCTAssertEqual(["App/ByHand.swift", "NOTES.md", "App/Half.swift"].map { file($0) }, ["a week of work\n", "a week of writing\n", "agent\n"], what, line: line)
        }
        var w = try cutOff()
        try Projects.setWorkState(w, "cancel")
        assertAllStands("cancelled")
        XCTAssertTrue(Activity.tail(w).contains("⚠︎ the last run was cut off, and nothing tells its changes to App/ByHand.swift, App/Half.swift, NOTES.md from yours"), Activity.tail(w))
        XCTAssertFalse(Activity.tail(w).contains("↩︎"), Activity.tail(w))
        XCTAssertEqual(refs(), [])

        w = try cutOff()
        try run { [self] in
            XCTAssertEqual(Set(try OwnerEdits.changed(p, work: w)), ["App/ByHand.swift", "App/Half.swift", "NOTES.md"], "it is the studio's to finish and commit")
            try write("NOTES.md", "agent\n"); try write("App/New.swift", "agent\n")
            XCTAssertEqual(Set(try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)), ["NOTES.md", "App/New.swift"])
            assertAllStands("the agent of the next run gave up")
            XCTAssertNil(file("App/New.swift"))
            XCTAssertEqual(try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w), [], "nothing is left to undo")
            try write("App/Half.swift", "agent 2\n")
            throw noQuota
        }
        try write("App/ByHand.swift", "a month of work\n")                                                         // while it waits for quota
        try run { [self] in
            try write("App/ByHand.swift", "agent\n")
            try OwnerEdits.undo(p, ["App/ByHand.swift"], work: w)
            XCTAssertEqual(file("App/ByHand.swift"), "a month of work\n")
            throw noQuota
        }
        try write("App/ByHand.swift", "a week of work\n")
        try Projects.setWorkState(w, "cancel")
        assertAllStands("went on, stopped at a quota limit, cancelled")
        XCTAssertEqual(refs(), [])
    }

    // What nothing tells apart after a run that was cut off is committed with the studio's work. From then on an undo goes back to the commit.
    func testWhatIsInDoubtAfterACutOffRunIsCommittedOnceAndThenSettled() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), hook = Files.join(repo, ".git/hooks/pre-commit")
        func commit() throws -> String? { var s: JSON = ["work_id": .int(w)]; return try Workflow.commit(p, &s, "build", ["provider": "sim"], "feat: timer") }
        try OwnerEdits.begin(p, work: w)
        try write("App/Half.swift", "agent\n"); try write("NOTES.md", "a week of writing\n")                       // cut off here
        try Files.write(hook, "#!/bin/sh\nexit 1\n")                       // the owner's edits get their commit, then the studio's is refused
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        try run { [self] in
            XCTAssertThrowsError(try commit())
            XCTAssertEqual(Git.run(repo, "show", "HEAD:NOTES.md"), "an hour of writing")
            try write("NOTES.md", "agent\n")
            XCTAssertEqual(try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w), ["NOTES.md"])
            XCTAssertEqual(["App/Half.swift", "NOTES.md"].map { file($0) }, ["agent\n", "a week of writing\n"])
            try FileManager.default.removeItem(atPath: hook)
            XCTAssertNotNil(try commit())
            XCTAssertEqual(Git.changed(repo), [])
            for f in ["App/Half.swift", "NOTES.md"] { try write(f, "agent 2\n") }
            XCTAssertEqual(Set(try OwnerEdits.undo(p, OwnerEdits.changed(p, work: w), work: w)), ["App/Half.swift", "NOTES.md"])
            XCTAssertEqual(["App/Half.swift", "NOTES.md"].map { file($0) }, ["agent\n", "a week of writing\n"])
        }
        XCTAssertEqual(subjects().filter { $0.hasPrefix("chore: uncommitted") }.count, 1)
    }

    // The next run of such an item could not begin, because the owner was in a merge. What the folder held then was taken for the agent's.
    func testARunThatCannotBeginAfterACutOffOneSaysNothingAboutTheAgents() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), merging = Files.join(repo, ".git/MERGE_HEAD")
        try OwnerEdits.begin(p, work: w)
        try write("App/ByHand.swift", "owner\n")                                                                    // cut off here
        try Files.write(merging, Git.run(repo, "rev-parse", "HEAD") + "\n")
        try run { XCTFail("must not start") }
        try FileManager.default.removeItem(atPath: merging)
        try Projects.setWorkState(w, "cancel")
        XCTAssertEqual(file("App/ByHand.swift"), "owner\n")
    }

    // An agent told git to ignore a file that its owner had not committed. For the studio it was deleted from then on: an undo put the old
    // text over what the owner had typed since, and no copy of that was kept.
    func testAFileThatAnAgentToldGitToIgnoreStaysInView() throws {
        let secrets = "Config/Secrets.xcconfig"
        func ignored(_ agent: String? = nil) throws -> Int {
            try write(secrets, "KEY = one\n")
            let w = try Projects.enqueue(slug, "feature", "Add a timer")
            try run { [self] in try write(".gitignore", "Config/\n"); if let agent { try write(secrets, agent) }; throw noQuota }
            return w
        }
        var w = try ignored()
        try write(secrets, "KEY = one\nSECOND = typed by the owner\n")
        try Projects.setWorkState(w, "cancel")
        XCTAssertEqual(file(secrets), "KEY = one\nSECOND = typed by the owner\n")
        XCTAssertNil(file(".gitignore"))

        w = try ignored("KEY = agent\n")
        try Projects.setWorkState(w, "cancel")
        XCTAssertEqual(file(secrets), "KEY = one\n", "what the agent wrote into it is undone like any other change")

        w = try ignored()
        try write(secrets, "KEY = two\n")
        try run { [self] in
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), [".gitignore"])
            try OwnerEdits.undo(p, [".gitignore"], work: w)
            XCTAssertEqual(try OwnerEdits.changed(p, work: w), [], "the owner's edit, in view again, is not the agent's")
            try write(".gitignore", "Config/\n")
            var s: JSON = ["work_id": .int(w)]
            XCTAssertNotNil(try Workflow.commit(p, &s, "build", ["provider": "sim"], "feat: timer"))
        }
        XCTAssertEqual(file(secrets), "KEY = two\n")
        XCTAssertEqual(Git.run(repo, "log", "--format=%h", "--", secrets), "", "what git ignores by now is not committed")
        assertOwnersFilesStand()
    }

    // The other way round, an undo must not take a file away that was out of view because its owner lets git ignore it.
    func testAFileThatItsOwnerLetsGitIgnoreSurvivesAnAgentThatShowsIt() throws {
        try write(".gitignore", "Secrets.xcconfig\n"); try write("Secrets.xcconfig", "KEY = one\n")
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try run { [self] in try write(".gitignore", "build/\n"); throw noQuota }
        try Projects.setWorkState(w, "cancel")
        XCTAssertEqual(["Secrets.xcconfig", ".gitignore"].map { file($0) }, ["KEY = one\n", "Secrets.xcconfig\n"])
    }

    /// Runs a small fix up to its project check, lets the owner act while only that check runs, and then lets it pass. The fix is not committed yet.
    private func whileACheckRuns(_ act: (Int) throws -> Void) throws -> Int {
        let checking = Files.join(tmp, "checking"), go = Files.join(tmp, "go"), starter = Decide.starter
        Decide.starter = {}
        defer { Decide.starter = starter; for f in [checking, go] { unlink(f) } }
        try Config.set("workflow.checks", "")
        let wait = "touch '\(checking)'; while [ ! -e '\(go)' ]; do sleep 0.02; done"
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", (["checks": [["name": "unit", "cmd": ["/bin/sh", "-c", J(wait)], "timeout": 20]]] as JSON).dump(), slug)
        let w = try Projects.enqueue(slug, "fix", "Timer label wrong", payload: ["pipeline": "small"]), s = Scheduler(maxParallel: 1)
        try s.lock()
        defer { s.unlock() }
        XCTAssertEqual(try s.tick(), [w])
        let end = Date().addingTimeInterval(15)
        while !Files.exists(checking), Date() < end { usleep(10_000) }
        XCTAssertNotNil(file(fixed), "no check runs")
        do { try act(w) } catch { XCTFail("\(error)") }
        try Files.write(go, "")
        s.waitAll()
        return w
    }
    private var fixed: String { "docs/sim/quick_fix.md" }

    // The owner stopped the work and went on in the folder at once. The check still ran, so their new edits counted as the agent's: a cancel
    // undid them, and after a pause they became part of the studio's fix.
    func testTheFolderIsTheOwnersAtOnceWhenTheyStopWorkDuringACheck() throws {
        func edit() throws { try write("NOTES.md", "after the stop\n"); try write("App/New.swift", "owner\n") }
        func assertEditsStand(_ what: String, line: UInt = #line) {
            XCTAssertEqual(["NOTES.md", "App/New.swift", fixed].map { file($0) }, ["after the stop\n", "owner\n", nil], what, line: line)
            XCTAssertEqual(refs(), [], what, line: line)
            XCTAssertFalse(subjects().contains { $0.hasPrefix("fix:") }, what, line: line)
        }
        var w = try whileACheckRuns { try Projects.setWorkState($0, "cancel"); try edit() }
        assertEditsStand("cancelled")
        let stops: [(String, String, (Int) throws -> Void, () throws -> Void)] = [
            ("paused", "paused", { try Projects.setWorkState($0, "pause") }, {}),
            ("everything paused", "queued", { _ in try Projects.pauseAll() }, { try Projects.pauseAll(false) }),
            ("app deactivated", "queued", { [slug] _ in try Projects.setProjectState(slug, "paused") }, { [slug] in try Projects.setProjectState(slug, "active") })]
        for (what, state, stop, goOn) in stops {
            try write("NOTES.md", "an hour of writing\n"); unlink(Files.join(repo, "App/New.swift"))
            w = try whileACheckRuns { try stop($0); try edit() }
            XCTAssertEqual(try DB.work(w)?["state"].s, state, what)
            XCTAssertNotNil(file(fixed), what)                                                                      // the work can go on with it
            try goOn()
            try Projects.setWorkState(w, "cancel")
            assertEditsStand(what)
        }
    }

    // Stopped and let go on again before the check had ended: the run never noticed, and committed the owner's edits as its fix.
    func testAPauseThatEndsDuringTheCheckStillKeepsTheOwnersEditsApart() throws {
        let w = try whileACheckRuns {
            try Projects.setWorkState($0, "pause")
            try write("App/New.swift", "owner\n")
            try Projects.setWorkState($0, "resume")
        }
        XCTAssertEqual(try DB.work(w)?["state"].s, "done")
        let fix = try XCTUnwrap(subjects().firstIndex { $0.hasPrefix("fix: Timer label wrong") }, "\(subjects())")
        XCTAssertEqual(Git.run(repo, "show", "--format=", "--name-only", "HEAD~\(fix)").lines, [fixed])
        XCTAssertEqual(file("App/New.swift"), "owner\n")
        XCTAssertTrue(subjects()[fix + 1].hasPrefix("chore: uncommitted changes found before studio work #\(w)"), "\(subjects())")
    }

    // Two items of an app stopped half-way in the same file. Undoing the second brought back what the first had left, and nobody knew whose it was.
    func testCancellingTwoItemsThatChangedTheSameFileUndoesBoth() throws {
        try write("App/Shared.swift", "v0\n"); checkedGit(repo, "add", "App/Shared.swift"); checkedGit(repo, "commit", "-qm", "owner: shared")
        let before = Set(Git.changed(repo))
        for (order, taken) in [([0, 1], false), ([1, 0], false), ([0, 1], true)] {
            let head = Git.run(repo, "rev-parse", "HEAD")
            let one = try Projects.enqueue(slug, "feature", "One")
            try run { [self] in try write("App/Shared.swift", "agent 1\n"); try write("App/One.swift", "agent 1\n"); try write("App/Taken.swift", "agent 1\n"); throw noQuota }
            try DB.workSet(one, ["state": "paused"])
            let two = try Projects.enqueue(slug, "feature", "Two")
            XCTAssertEqual(try Scheduler(maxParallel: 1) { [self] _ in try write("App/Shared.swift", "agent 2\n"); throw noQuota }.tick(wait: true), [two])
            if taken { checkedGit(repo, "add", "App/Taken.swift"); checkedGit(repo, "commit", "-qm", "owner: that part is good", "App/Taken.swift") }
            for i in order { try Projects.setWorkState([one, two][i], "cancel") }
            XCTAssertEqual(file("App/Shared.swift"), "v0\n", "\(order)")
            XCTAssertNil(file("App/One.swift"), "\(order)")
            XCTAssertEqual(file("App/Taken.swift"), taken ? "agent 1\n" : nil, "\(order)")
            XCTAssertEqual(Set(Git.changed(repo)), before, "\(order)")
            XCTAssertEqual(refs(), [])
            assertOwnersFilesStand()
            checkedGit(repo, "reset", "-q", "--mixed", head)
        }
    }

    // One of them goes on: what it changes in that file is its own, and giving up takes it back to how it was before both.
    func testAnItemThatGoesOnDoesNotBringBackWhatACancelledOneHadLeft() throws {
        try write("App/Shared.swift", "v0\n"); checkedGit(repo, "add", "App/Shared.swift"); checkedGit(repo, "commit", "-qm", "owner: shared")
        let one = try Projects.enqueue(slug, "feature", "One")
        try run { [self] in try write("App/Shared.swift", "agent 1\n"); throw noQuota }
        try DB.workSet(one, ["state": "paused"])
        let two = try Projects.enqueue(slug, "feature", "Two")
        XCTAssertEqual(try Scheduler(maxParallel: 1) { [self] _ in try write("App/Shared.swift", "agent 2\n"); throw noQuota }.tick(wait: true), [two])
        try Projects.setWorkState(one, "cancel")
        XCTAssertEqual(file("App/Shared.swift"), "agent 2\n")
        try run { [self] in
            XCTAssertEqual(try OwnerEdits.changed(p, work: two), ["App/Shared.swift"])
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: two), work: two)
            XCTAssertEqual(file("App/Shared.swift"), "v0\n")
        }
    }

    // git refused to save the start of an item whose agent had turned a file into a folder: it never went on, and cancelling it undid nothing.
    func testEveryKindOfChangeCanBeUndone() throws {
        let fm = FileManager.default
        func path(_ f: String) -> String { Files.join(repo, f) }
        /// The files on the disk. It keeps the old case of a name that only differs in that, and so does git.
        func listed() -> Set<String> {
            Set((fm.enumerator(atPath: repo)?.allObjects as? [String] ?? []).filter { f in
                !f.hasPrefix(".git") && (try? fm.attributesOfItem(atPath: path(f))[.type] as? FileAttributeType) != .typeDirectory }.map { $0.lowercased() })
        }
        for f in ["Tool", "Dir/a.txt", "Dir/b.txt", "App/Old Name.swift", "Notes.swift", "Grüße.md", "[a]*.md", "a1.md", "run.sh", "target.txt"] { try write(f, "owner: \(f)\n") }
        try fm.createSymbolicLink(atPath: path("link"), withDestinationPath: "target.txt")
        try fm.createSymbolicLink(atPath: path("dirlink"), withDestinationPath: "Dir")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: files")
        try write("App/New by owner.swift", "not committed\n"); try write("Grüße.md", "not committed\n")
        let before = try Git.tree(repo), files = listed()
        func change(_ body: @escaping () throws -> Void, line: UInt = #line) throws {
            let w = try Projects.enqueue(slug, "feature", "Many kinds")
            for goesOn in [false, true] { try run { if !goesOn { try body() }; throw self.noQuota } }
            let item = try XCTUnwrap(DB.work(w))
            XCTAssertEqual(item["state"].s, "waiting_quota", item["blocker"].s, line: line)
            try Projects.setWorkState(w, "cancel")
            XCTAssertEqual(Git.differ(repo, before, try Git.tree(repo)), [], line: line)
            XCTAssertEqual(listed(), files, line: line)
            XCTAssertEqual(refs(), [], line: line)
        }
        try change { [self] in
            try fm.removeItem(atPath: path("Tool")); try write("Tool/Main.swift", "agent\n")                       // a file became a folder
            try fm.removeItem(atPath: path("Dir")); try write("Dir", "agent\n")                                    // a folder became a file
            try fm.removeItem(atPath: path("link")); try write("link", "agent\n")                                  // a link became a file
            try fm.removeItem(atPath: path("dirlink")); try write("dirlink/a.txt", "agent\n")                      // a link to a folder became one
            try fm.moveItem(atPath: path("App/Old Name.swift"), toPath: path("App/New Name.swift"))
            checkedGit(repo, "mv", "Notes.swift", "notes.swift")
            try write("Neu/ä ö.swift", "agent\n"); try write("Grüße.md", "agent\n")
            try write("[a]*.md", "agent\n")                                                                        // looks like a pattern
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path("run.sh"))
            try fm.removeItem(atPath: path("App/New by owner.swift"))
        }
        try change {
            try fm.removeItem(atPath: path("Dir")); try fm.createSymbolicLink(atPath: path("Dir"), withDestinationPath: "App")
            try fm.removeItem(atPath: path("target.txt")); try fm.moveItem(atPath: path("App"), toPath: path("target.txt"))
        }
    }

    func testTheSavedStatesAreBounded() throws {
        for w in 1...OwnerEdits.keepItems + 3 { try OwnerEdits.begin(p, work: w); OwnerEdits.end(p, work: w) }
        for kind in ["start", "left"] {
            let kept = Git.run(repo, "for-each-ref", "--format=%(refname:lstrip=3)", "refs/studio-\(kind)").lines.compactMap { Int($0.prefix { $0 != "-" }) }
            XCTAssertEqual(kept.sorted(), Array(4...OwnerEdits.keepItems + 3), kind)
        }
    }

    // The studio's commit ended the owner's merge, with the conflict marks still in the file.
    func testWorkDoesNotStartInAnUnfinishedMerge() throws {
        func commit(_ text: String) throws { try Files.write(Files.join(repo, "NOTES.md"), text); checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", text) }
        try commit("both")
        checkedGit(repo, "checkout", "-qb", "theirs"); try commit("theirs")
        checkedGit(repo, "checkout", "-q", "-"); try commit("mine")
        let head = Git.run(repo, "rev-parse", "HEAD")
        XCTAssertFalse(Sh.run(["git", "-C", repo, "merge", "theirs"]).ok)
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try Scheduler(maxParallel: 1).drain()
        let item = try XCTUnwrap(DB.work(w))
        XCTAssertEqual(item["state"].s, "blocked")
        XCTAssertTrue(item["blocker"].s.hasPrefix("a merge is not finished in \(repo)"), item["blocker"].s)
        XCTAssertEqual(Git.run(repo, "rev-parse", "HEAD", "MERGE_HEAD").lines, [head, Git.run(repo, "rev-parse", "theirs")])
        checkedGit(repo, "merge", "--abort")
        XCTAssertNoThrow(try OwnerEdits.begin(p, work: w))
        // `git stash pop` leaves the same marks in the files, and nothing else that says so
        try Files.write(Files.join(repo, "NOTES.md"), "stashed"); checkedGit(repo, "stash", "-q"); try commit("newer")
        XCTAssertFalse(Sh.run(["git", "-C", repo, "stash", "pop"]).ok)
        XCTAssertThrowsError(try OwnerEdits.begin(p, work: w)) { XCTAssertTrue("\($0)".contains("a merge is not finished"), "\($0)") }
    }

    // There, every file of the owner's looked like the agent's, and an undo deleted them.
    func testWorkDoesNotStartOnABranchWithoutACommit() throws {
        checkedGit(repo, "checkout", "-q", "--orphan", "fresh")
        let w = try Projects.enqueue(slug, "feature", "Add a timer"), before = Git.changed(repo)
        try Scheduler(maxParallel: 1).drain()
        let blocker = try XCTUnwrap(DB.work(w))["blocker"].s
        XCTAssertTrue(blocker.hasPrefix("the branch in \(repo) has no commit yet"), blocker)
        assertOwnersFilesStand()
        XCTAssertEqual(Git.changed(repo), before)
    }

    func testWorkDoesNotStartOnEditsThatCannotBeSaved() throws {
        checkedGit(tmp, "init", "-q", Files.join(repo, "nested"))                                                  // git cannot add a repository without a commit
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try Scheduler(maxParallel: 1).drain()
        let item = try XCTUnwrap(DB.work(w))
        XCTAssertEqual(item["state"].s, "blocked")
        XCTAssertTrue(item["blocker"].s.contains("cannot be saved") && item["blocker"].s.contains("nested"), item["blocker"].s)
        XCTAssertNil(file("docs/sim/build.md"))
        assertOwnersFilesStand()
    }
}
