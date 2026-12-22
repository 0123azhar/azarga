// Studio branch sync for adopted apps: fast-forward, merge, conflict abort, reset with backup, undo, lease and dirty guards.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class SyncTests: Base {
    var repo = "", wt = ""

    func commit(_ cwd: String, _ file: String, _ text: String) throws {
        try text.write(toFile: Files.join(cwd, file), atomically: true, encoding: .utf8)
        checkedGit(cwd, "add", "."); checkedGit(cwd, "commit", "-qm", file + " " + text)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        repo = try gitRepo()
        checkedGit(repo, "branch", "-M", "main")
        try commit(repo, "a.txt", "1")
        wt = try Projects.adopt(repo, "Demo")["workdir"].s
    }

    func testSwitchSharedAndBack() throws {
        try commit(wt, "s.txt", "1")
        XCTAssertThrowsError(try Sync.setShared("demo", true))                               // undelivered studio commits
        XCTAssertTrue(try Sync.run("demo", .deliver).0)
        XCTAssertTrue(try Sync.setShared("demo", true).0)
        XCTAssertEqual(Files.resolve(try DB.project("demo")!["workdir"].s), Files.resolve(repo))
        XCTAssertFalse(Files.exists(wt)); XCTAssertFalse(try Sync.status("demo")["adopted"].truthy)
        XCTAssertFalse(try Sync.setShared("demo", true).0)                                   // already shared
        XCTAssertTrue(try Sync.setShared("demo", false).0)
        XCTAssertTrue(try Sync.status("demo")["adopted"].truthy)
        XCTAssertTrue(Files.exists(Files.join(wt, "s.txt")))
    }

    func testFastForwardMergeConflictResetUndo() throws {
        try commit(repo, "a.txt", "2")                                                       // owner pushes
        XCTAssertEqual(try Sync.status("demo")["behind"].int, 1)
        XCTAssertEqual(try Sync.run("demo", .ff).0, true)
        XCTAssertEqual(Files.read(Files.join(wt, "a.txt")), "2")

        try commit(wt, "b.txt", "studio")                                                   // diverge without conflict
        try commit(repo, "c.txt", "owner")
        XCTAssertFalse(try Sync.run("demo", .ff).0)                                         // ff refuses to merge
        XCTAssertTrue(try Sync.run("demo").0)
        XCTAssertTrue(Files.exists(Files.join(wt, "b.txt")) && Files.exists(Files.join(wt, "c.txt")))

        try commit(wt, "a.txt", "studio")                                                   // conflicting change
        try commit(repo, "a.txt", "owner")
        let tip = Git.run(wt, "rev-parse", "HEAD")
        let (changed, what, lines) = try Sync.run("demo")
        XCTAssertFalse(changed); XCTAssertTrue(what.contains("conflicts"), what); XCTAssertEqual(lines, ["conflict: a.txt"])
        XCTAssertEqual(Git.run(wt, "rev-parse", "HEAD"), tip)
        XCTAssertTrue(Git.changed(wt).isEmpty)

        XCTAssertTrue(try Sync.run("demo", .reset).0)
        XCTAssertEqual(Git.run(wt, "rev-parse", "HEAD"), Git.run(repo, "rev-parse", "main"))
        XCTAssertTrue(try Sync.run("demo", .undo).0)
        XCTAssertEqual(Git.run(wt, "rev-parse", "HEAD"), tip)
    }

    func testDeliver() throws {
        try commit(wt, "b.txt", "studio")
        try commit(repo, "c.txt", "owner")                                                  // diverged: merge first, then ff main
        XCTAssertTrue(try Sync.run("demo", .deliver).0)
        XCTAssertEqual(Git.run(repo, "rev-parse", "main"), Git.run(wt, "rev-parse", "HEAD"))
        XCTAssertTrue(Files.exists(Files.join(repo, "b.txt")))                               // owner checkout on main updated
        XCTAssertEqual(try Sync.status("demo")["ahead"].int, 0)
        XCTAssertFalse(try Sync.run("demo", .deliver).0)                                    // nothing left
        checkedGit(repo, "checkout", "-qb", "other")                                               // main not checked out: ref moves
        try commit(wt, "d.txt", "studio")
        XCTAssertTrue(try Sync.run("demo", .deliver).0)
        XCTAssertEqual(Git.run(repo, "rev-parse", "main"), Git.run(wt, "rev-parse", "HEAD"))
    }

    func testGuards() throws {
        try commit(repo, "a.txt", "2")
        try "x".write(toFile: Files.join(wt, "dirty.txt"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Sync.run("demo"))
        try FileManager.default.removeItem(atPath: Files.join(wt, "dirty.txt"))
        XCTAssertTrue(try DB.leaseAcquire("repo:demo", "work:1"))
        XCTAssertThrowsError(try Sync.run("demo"))
        try DB.leaseRelease("repo:demo", "work:1")
        let tip = Git.run(wt, "rev-parse", "HEAD")                                                 // a mistyped mode merged instead
        let out = OwnerMCP().call("sync_app", ["app": "demo", "mode": "undo!"])
        XCTAssertTrue(out.hasPrefix("FAIL") && out.contains("status, merge, deliver"), out)
        XCTAssertEqual(Git.run(wt, "rev-parse", "HEAD"), tip)
        XCTAssertTrue(OwnerMCP().call("sync_app", ["app": "demo"]).hasPrefix("OK"))
    }

    func testSaveAndDiscardLeftovers() throws {
        let tip = Git.run(wt, "rev-parse", "HEAD"), f = Files.join(wt, "left.txt")
        try "x".write(toFile: f, atomically: true, encoding: .utf8)
        XCTAssertTrue(try Sync.status("demo")["dirty"].truthy)
        XCTAssertTrue(try Sync.run("demo", .discard).0)
        XCTAssertFalse(Files.exists(f)); XCTAssertEqual(Git.run(wt, "rev-parse", "HEAD"), tip)
        XCTAssertTrue(try Sync.run("demo", .undo).0)          // discarded changes come back as a commit
        XCTAssertTrue(Files.exists(f)); XCTAssertTrue(Git.changed(wt).isEmpty)
        try "y".write(toFile: f, atomically: true, encoding: .utf8)
        XCTAssertTrue(try Sync.run("demo", .save).0)
        XCTAssertTrue(Git.changed(wt).isEmpty)
        XCTAssertFalse(try Sync.run("demo", .save).0)         // nothing left
    }

    func testWorkspaceOpensOwnerCheckout() throws {
        let (f, _) = try Projects.workspace("demo")
        let ws = JSON.parse(try String(contentsOfFile: f, encoding: .utf8)) ?? .null
        XCTAssertEqual(ws["folders"][0]["path"].s, repo)
        XCTAssertNil(ws["settings"]["mcp"]["servers"]["studio-demo"].str)
        XCTAssertFalse(ws["settings"]["mcp"]["servers"]["studio-demo"].truthy)
    }

    func testAppView() throws {
        try commit(wt, "b.txt", "studio")
        _ = AppState.refreshGit()
        try commit(repo, "a.txt", "2")
        let app = try AppState.state()["apps"].arr.first { $0["slug"].s == "demo" }!
        XCTAssertEqual([app["sync"]["ahead"].int, app["sync"]["behind"].int], [1, 1])
        XCTAssertEqual(app["sync"]["studio_commits"].strings.count, 1)
        XCTAssertEqual(app["repos"].arr.map { $0["label"].s }, ["Your checkout · edit here", "Studio worktree · do not edit"])
        XCTAssertTrue(AppState.sync("demo", .merge)["ok"].truthy)
        XCTAssertFalse(AppState.sync("demo", .undo)["message"].s.isEmpty)
    }

    func testCompletedWorkCleansOnlyContainedBranches() throws {
        checkedGit(repo, "branch", "work-10-restore-page")
        try commit(repo, "diverged.txt", "keep")
        checkedGit(repo, "branch", "work-10-diverged")
        checkedGit(repo, "checkout", "main")
        let p = try XCTUnwrap(try DB.project("demo"))
        let kept = try Workflow.cleanupWorkBranches(10, p)
        XCTAssertTrue(kept.contains("work-10-diverged"))
        XCTAssertTrue(Git.run(repo, "show-ref", "--verify", "--quiet", "refs/heads/work-10-diverged").isEmpty)
        XCTAssertFalse(Sh.run(["git", "-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/work-10-restore-page"]).ok)
    }

    func testCombineCommitsOwnerFilesSettlesVersionConflictAndDelivers() throws {
        try commit(repo, "versión.json", "{\n  \"version\": \"0.2.3\"\n}\n")
        XCTAssertTrue(try Sync.run("demo", .ff).0)
        try commit(wt, "versión.json", "{\n  \"version\": \"0.2.6\"\n}\n")                        // studio bumped further
        try commit(wt, "s.txt", "studio")
        try "{\n  \"version\": \"0.2.4\"\n}\n".write(toFile: Files.join(repo, "versión.json"), atomically: true, encoding: .utf8)   // owner: uncommitted
        try "mine".write(toFile: Files.join(repo, "o.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try Sync.status("demo")["mine"].int, 2)
        let (ok, what, notes) = try Sync.combine("demo")
        XCTAssertTrue(ok, what + notes.joined(separator: "|"))
        XCTAssertTrue((Files.read(Files.join(repo, "versión.json")) ?? "").contains("0.2.6"))                 // higher version kept, in the owner's checkout too
        XCTAssertTrue(Files.exists(Files.join(repo, "s.txt")) && Files.exists(Files.join(wt, "o.txt")))
        let st = try Sync.status("demo")
        XCTAssertEqual([st["ahead"].int, st["behind"].int, st["mine"].int], [0, 0, 0])
        XCTAssertFalse(try Sync.combine("demo").0)                                              // nothing left to do

        try commit(wt, "a.txt", "studio"); try commit(repo, "a.txt", "owner")                   // a real conflict still stops, nothing changed
        let tip = Git.run(wt, "rev-parse", "HEAD")
        XCTAssertFalse(try Sync.combine("demo").0)
        XCTAssertEqual(Git.run(wt, "rev-parse", "HEAD"), tip)
    }
}
