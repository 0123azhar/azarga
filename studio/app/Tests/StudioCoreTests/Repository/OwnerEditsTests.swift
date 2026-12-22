// What the owner has not committed in a folder they share with the studio stays theirs while work runs.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class OwnerEditsTests: WorkflowBase {
    var repo: String { p["workdir"].s }
    func file(_ path: String) -> String? { Files.read(Files.join(repo, path)) }
    func subjects() -> [String] { Git.run(repo, "log", "--format=%s").lines }
    func state(_ w: Int) throws -> JSON { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str) ?? [:] }

    /// An app made with `studio new` is worked on in the owner's own folder. They have changed a file, added one and deleted one.
    override func setUpWithError() throws {
        try super.setUpWithError()
        Config.set("notify.channels", ["sim"])
        try Files.write(Files.join(repo, "NOTES.md"), "old\n")
        try Files.write(Files.join(repo, "gone.txt"), "x\n")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: notes")
        try Files.write(Files.join(repo, "NOTES.md"), "an hour of writing\n")
        try Files.write(Files.join(repo, "App/Mine.swift"), "let mine = 1\n")
        try FileManager.default.removeItem(atPath: Files.join(repo, "gone.txt"))
    }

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
        let base = try state(w)["base"].s                                    // QA is told to review `git diff <base>..HEAD`
        let reviewed = Git.run(repo, "diff", "--name-only", "\(base)..HEAD")
        XCTAssertTrue(reviewed.contains("docs/sim/build.md") && !reviewed.contains("NOTES.md"), reviewed)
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
        try OwnerEdits.keep(p, work: w)
        XCTAssertEqual(try OwnerEdits.changed(p), [])
        for f in ["NOTES.md", "App/Mine.swift", "gone.txt", "new file.txt"] { try Files.write(Files.join(repo, f), "agent\n") }
        let changed = try OwnerEdits.changed(p)
        XCTAssertEqual(Set(changed), ["NOTES.md", "App/Mine.swift", "gone.txt", "new file.txt"])
        OwnerEdits.undo(p, changed, work: w)
        assertOwnersFilesStand()
        XCTAssertNil(file("new file.txt"))
        XCTAssertEqual(try OwnerEdits.changed(p), [])
        let undone = Git.run(repo, "for-each-ref", "--sort=-refname", "--format=%(objectname)", all).lines
        XCTAssertEqual(undone.count, OwnerEdits.keepUndone)
        XCTAssertEqual(Git.run(repo, "show", undone[0] + ":new file.txt"), "agent")
        XCTAssertTrue(Activity.tail(w).contains(undone[0].prefix(7)), Activity.tail(w))
    }

    // With edits of the owner's in the folder, a fix that changed nothing looked like a change: it was checked, committed and done.
    func testAFixThatChangesNothingIsNotTakenForAChange() throws {
        Config.set("small_fix.enabled", true)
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
        try OwnerEdits.keep(p, work: w)
        _ = try Experts.dispatch(w, "build", "build", "Add a timer", "do it", Schemas.buildResult)
        XCTAssertNotNil(file("docs/sim/build.md"))
        try Scheduler(maxParallel: 1).drain()
        XCTAssertEqual(Git.changed(repo), [])
        XCTAssertFalse(Git.run(repo, "log", "--format=%h", "--", "docs/sim/build.md").isEmpty)
        assertOwnersFilesStand()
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
        XCTAssertNoThrow(try OwnerEdits.keep(p, work: w))
        // `git stash pop` leaves the same marks in the files, and nothing else that says so
        try Files.write(Files.join(repo, "NOTES.md"), "stashed"); checkedGit(repo, "stash", "-q"); try commit("newer")
        XCTAssertFalse(Sh.run(["git", "-C", repo, "stash", "pop"]).ok)
        XCTAssertThrowsError(try OwnerEdits.keep(p, work: w)) { XCTAssertTrue("\($0)".contains("a merge is not finished"), "\($0)") }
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
