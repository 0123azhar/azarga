// An app whose folder moved, is on a disk that is not connected, or cannot be read: what the studio says, where it looks, which folder
// it accepts as the app's new place, and how the work goes on.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class AppFolderTests: Base {
    var repo = "", wt = ""
    var app: JSON { get throws { try XCTUnwrap(try DB.project("demo")) } }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let places = AppFolder.places, starter = Decide.starter
        addTeardownBlock { AppFolder.places = places; Decide.starter = starter }
        AppFolder.places = { [] }                                       // never searches the owner's disks
        Decide.starter = {}
        try Config.set("notify.channels", ["sim"])
        repo = try gitRepo("old/repos/demo")
        try commit(repo, "a.txt")
        wt = try Projects.adopt(repo, "Demo")["workdir"].s
        try DB.x("INSERT INTO evidence(ts,project,kind,check_name,target,result,commit_sha) VALUES(?,?,?,?,?,?,?)",
                 now(), "demo", "build-only", "build", "macOS", "pass", Git.head(repo) + "+dirty")
    }

    func commit(_ folder: String, _ file: String) throws {
        try "1".write(toFile: Files.join(folder, file), atomically: true, encoding: .utf8)
        checkedGit(folder, "add", "."); checkedGit(folder, "commit", "-qm", file)
    }

    /// The owner moves the folder in Finder, or unplugs its disk.
    func moved(to place: String) throws -> String {
        let to = Files.join(tmp, place)
        try Files.mkdir((to as NSString).deletingLastPathComponent)
        try FileManager.default.moveItem(atPath: repo, toPath: to)
        _ = AppState.refreshGit()
        return to
    }

    func queue() throws -> Int { try DB.x("INSERT INTO work(project,kind,title,created,updated) VALUES('demo','feature','t',?,?)", now(), now()).lastRowId }

    // -------------------------------------------------- the new place
    func testTheStudiosOwnCopyFollowsTheMovedRepository() throws {
        try commit(wt, "studio.txt")
        try "unfinished".write(toFile: Files.join(wt, "left.txt"), atomically: true, encoding: .utf8)
        let tip = Git.head(wt), to = try moved(to: "disk/repos/demo")
        XCTAssertFalse(Sh.run(["git", "-C", wt, "status"]).ok, "the copy has lost its repository")
        XCTAssertEqual(try AppFolder.move("demo", to: to).0, "demo is now at \(to)")
        XCTAssertEqual([try app["repo"].s, try app["workdir"].s], [to, wt])
        XCTAssertNil(AppFolder.trouble(try app))
        XCTAssertEqual(Git.head(wt), tip)
        XCTAssertEqual(Git.changed(wt), ["left.txt"])
        XCTAssertTrue(try Sync.run("demo", .save).0)
        XCTAssertTrue(try Sync.run("demo", .deliver).0)                  // both sides work together again
        XCTAssertTrue(Files.exists(Files.join(to, "studio.txt")) && Files.exists(Files.join(to, "left.txt")))
    }

    func testACopyThatIsGoneTooIsMadeAgainFromTheStudiosBranch() throws {
        try commit(wt, "studio.txt")
        let tip = Git.head(wt), to = try moved(to: "disk/repos/demo")
        try FileManager.default.removeItem(atPath: wt)
        try AppFolder.move("demo", to: to)
        XCTAssertEqual(Git.head(wt), tip)
        XCTAssertEqual(Git.run(wt, "branch", "--show-current"), "studio/demo")
        XCTAssertEqual(try Sync.status("demo")["ahead"].int, 1)
    }

    func testASharedFolderMovesWithItsWorkspaceAndRestorePoints() throws {
        XCTAssertTrue(try Sync.setShared("demo", true).0)
        let workspace = try Projects.workspace("demo").0
        try "edit".write(toFile: Files.join(repo, "a.txt"), atomically: true, encoding: .utf8)
        let point = try Restore.save(repo: repo, note: "before", withApp: false)["name"].s
        let to = try moved(to: "disk/repos/demo")
        try Files.mkdir(Files.join(to, "App"))
        try AppFolder.move("demo", to: Files.join(to, "App"))            // any folder in the repository names it
        XCTAssertEqual([try app["repo"].s, try app["workdir"].s], [to, to])
        XCTAssertEqual(JSON.parse(Files.read(workspace) ?? "")?["folders"][0]["path"].s, to)
        try "bad".write(toFile: Files.join(to, "a.txt"), atomically: true, encoding: .utf8)
        _ = try Restore.restore(point, app: false)
        XCTAssertEqual(Files.read(Files.join(to, "a.txt")), "edit")
    }

    func testOnlyTheAppsOwnRepositoryIsTaken() throws {
        func refused(_ folder: String, _ why: String, line: UInt = #line) {
            XCTAssertThrowsError(try AppFolder.move("demo", to: folder), line: line) { XCTAssertTrue("\($0)".contains(why), "\($0)", line: line) }
        }
        let other = try gitRepo("other"), to = try moved(to: "disk/repos/demo")
        refused(Files.join(tmp, "nothing"), "is not the main folder of a git repository")
        refused(wt, "is not the main folder of a git repository")
        refused(other, "it has none of the commits the studio recorded for demo")
        _ = try Projects.adopt(other, "Other")
        refused(other, "belongs to another app in the studio")
        let renamed = try gitRepo("renamed")
        try DB.x("DELETE FROM evidence")
        refused(renamed, "so it takes only a folder that is still called demo")
        XCTAssertTrue(try DB.leaseAcquire("repo:demo", "work:1"))
        refused(to, "work is running on demo")
        try DB.leaseRelease("repo:demo", "work:1")
        XCTAssertEqual([try app["repo"].s, try app["workdir"].s], [repo, wt], "a refusal changes nothing")
        XCTAssertTrue(try DB.leaseAcquire("repo:demo", "work:2"), "and keeps no lease")
    }

    // The products folder can be a symlink. The studio stored the app's folder once with it and once without.
    func testASharedFolderBehindASymlinkStaysShared() throws {
        XCTAssertTrue(try Sync.setShared("demo", true).0)
        let link = Files.join(tmp, "products")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: Files.join(tmp, "old/repos"))
        try DB.x("UPDATE projects SET repo=? WHERE slug='demo'", Files.join(link, "demo"))
        let point = try Restore.save(repo: repo, note: "before", withApp: false)["name"].s
        let to = try moved(to: "disk/repos/demo")
        try AppFolder.move("demo", to: to)
        XCTAssertEqual([try app["repo"].s, try app["workdir"].s], [to, to])
        XCTAssertFalse(Files.exists(repo), "no copy at the old place")
        XCTAssertNoThrow(try Restore.restore(point, app: false))
    }

    func testAMoveLeavesTheRestorePointsOfOtherRepositoriesAlone() throws {
        let clone = Files.join(tmp, "clone"), point = try Restore.save(repo: repo, note: "demo", withApp: false)
        XCTAssertTrue(Sh.run(["git", "clone", "-q", repo, clone]).ok)                          // with demo's restore tag
        let other = try gitRepo("other"), foreign = try Restore.save(repo: other, note: "other", withApp: false)
        try FileManager.default.removeItem(atPath: other)
        XCTAssertEqual(Git.run(clone, "rev-parse", "refs/tags/" + point["tag"].s), point["commit"].s)
        Restore.moved(from: "/gone", to: clone)
        XCTAssertEqual(Set(Restore.list().map { $0["repo"].s }), [point["repo"].s, foreign["repo"].s])
    }

    // Claude finds a session only from the folder it ran in, and the agent was told not to read the code again.
    func testUnfinishedWorkStartsNewSessionsInANewFolder() throws {
        func sessions() throws -> [String] {
            [try DB.one("SELECT session_id FROM steps WHERE state='paused'")!["session_id"].s, try DB.one("SELECT session_id FROM steps WHERE state='done'")!["session_id"].s,
             JSON.parse(try DB.one("SELECT state FROM wf")!["state"].s)!.dump(), try app["chats"].dump()]
        }
        let id = try queue(), saved = #"{"session":{"id":"s1","provider":"claude"},"summary":"kept"}"#
        for state in ["paused", "done"] { try DB.x("INSERT INTO steps(work_id,project,node,state,session_id) VALUES(?,'demo','build',?,'s1')", id, state) }
        try DB.x("INSERT INTO wf(work_id,next,state,updated) VALUES(?,'build',?,?)", id, saved, now())
        _ = try Projects.chat("demo", "claude", sessionId: "c1")
        let first = try moved(to: "disk/repos/demo")
        try AppFolder.move("demo", to: first)
        XCTAssertEqual(try sessions(), ["s1", "s1", JSON.parse(saved)!.dump(), #"{"claude":"c1"}"#], "the studio's own copy stays where it is")
        repo = first
        try DB.x("UPDATE work SET state='done'")
        XCTAssertTrue(try Sync.setShared("demo", true).0)
        try AppFolder.move("demo", to: try moved(to: "elsewhere/demo"))
        XCTAssertEqual(try sessions(), ["", "s1", #"{"summary":"kept"}"#, "{}"])
    }

    // -------------------------------------------------- what is wrong, and where the folder is
    func testEachProblemHasItsReasonAndRemedy() throws {
        XCTAssertNil(AppFolder.trouble(try app))
        XCTAssertNil(AppFolder.trouble(["slug": "x", "repo": "", "workdir": ""]), "a project without a folder has nothing to lose")
        let disk = AppFolder.trouble(["slug": "x", "repo": J("/Volumes/No disk \(randomHex(6))/repos/x")])
        XCTAssertEqual(disk?.kind, .disk)
        XCTAssertEqual(disk?.fix, "Connect the disk.")
        XCTAssertEqual(chmod(repo, 0), 0)
        let locked = AppFolder.trouble(try app)
        XCTAssertEqual(chmod(repo, 0o755), 0)
        XCTAssertEqual(locked?.why, "The folder \(repo) cannot be read: Permission denied.")
        _ = try moved(to: "elsewhere")
        XCTAssertEqual(AppFolder.trouble(try app)?.kind, .gone)
    }

    func testTheSearchGoesByRecordedCommitsNotByName() throws {
        let to = try moved(to: "disk/backup/repos/demo")
        _ = try gitRepo("home/repos/demo")                               // the same name in a likelier place, but another repository
        AppFolder.places = { [tmp] in [Files.join(tmp, "home"), Files.join(tmp, "disk/backup")] }
        XCTAssertEqual(try AppFolder.find(try app), [to])
        AppFolder.places = { [] }
        XCTAssertEqual(try AppFolder.find(try app), [])
        _ = try Projects.adopt(try gitRepo("disk/backup/repos/other"), "Other")
        XCTAssertEqual(try AppFolder.find(try app), [to], "apps often move together")
        try DB.x("DELETE FROM evidence")
        XCTAssertEqual(try AppFolder.find(try app), [], "without a recorded commit a folder is only a guess")
    }

    // Every item failed with "cannot launch …/codex": no program starts in a folder that is not there.
    func testAStudioCopyThatIsGoneIsMadeAgainBeforeTheWork() throws {
        try commit(wt, "studio.txt")
        let tip = Git.head(wt), id = try queue(), found = Locked("")
        try FileManager.default.removeItem(atPath: wt)
        XCTAssertEqual(try Scheduler(maxParallel: 1) { [wt] _ in found.withValue { $0 = Git.head(wt) } }.tick(wait: true), [id])
        XCTAssertEqual(found.v, tip)
        XCTAssertEqual(try DB.work(id)!["state"].s, "done")
        XCTAssertTrue(Files.read(Activity.path(id))?.contains("made it again from its branch") == true)
        // `folder APP --separate` said that the app already has a copy
        try FileManager.default.removeItem(atPath: wt)
        XCTAssertEqual(CLI.main(["folder", "demo", "--separate"]).out, "OK: the studio's copy at \(wt) was gone; made it again on studio/demo\n")
        XCTAssertEqual(Git.head(wt), tip)
        XCTAssertTrue(CLI.main(["folder", "demo", "--separate"]).out.contains("already uses a separate studio copy"))
    }

    // -------------------------------------------------- the work
    // The item failed with whatever git error came first, used up its attempts and ended as failed.
    func testWorkWaitsForTheFolderAndContinuesByItself() throws {
        let id = try queue(), ran = Locked(0), s = Scheduler(maxParallel: 1) { _ in ran.withValue { $0 += 1 } }
        let away = try moved(to: "unplugged")
        XCTAssertEqual(try s.tick(wait: true), [id])
        let w = try XCTUnwrap(try DB.work(id))
        XCTAssertEqual([w["state"].s, w["blocker"].s], ["blocked", "folder not available: The folder \(repo) does not exist any more."])
        XCTAssertTrue(w["next_action"].s.hasSuffix("The work then continues by itself."))
        XCTAssertEqual([w["attempts"].int, ran.v], [0, 0])
        XCTAssertEqual(try s.tick(wait: true), [], "still away")
        try FileManager.default.moveItem(atPath: away, toPath: repo)
        XCTAssertEqual(try s.tick(wait: true), [id])
        XCTAssertEqual([ran.v, try DB.work(id)!["attempts"].int], [1, 0])
        XCTAssertEqual(try DB.work(id)!["state"].s, "done")
    }

    func testTheWindowShowsTheProblemTakesTheFolderAndStartsTheWork() throws {
        let started = Locked(0)
        Decide.starter = { started.withValue { $0 += 1 } }
        let to = try moved(to: "disk/repos/demo")
        AppFolder.places = { [tmp] in [Files.join(tmp, "disk")] }
        var st = try AppState.state()
        XCTAssertEqual(st["apps"][0]["trouble"]["kind"].s, "gone")
        XCTAssertEqual(st["apps"][0]["trouble"]["found"].strings, [to])
        XCTAssertEqual(st["waits"].strings, ["Demo: " + st["apps"][0]["now"].s])
        XCTAssertTrue(st["apps"][0]["now"].s.hasPrefix("The folder \(repo) does not exist any more."))
        let id = try queue()
        _ = try Scheduler(maxParallel: 1, runner: { _ in }).tick(wait: true)
        st = try AppState.state()
        XCTAssertEqual(st["decisions"].arr.map { $0["work"].int }, [id])
        XCTAssertEqual(st["waits"].arr, [], "the blocked item already says it")
        try AppState.resumeFolders()
        XCTAssertEqual(started.v, 0)
        let bad = AppState.moveFolder("demo", to: tmp)
        XCTAssertFalse(bad["ok"].truthy)
        XCTAssertTrue(bad["message"].s.hasPrefix("The folder was not changed: "), bad["message"].s)
        let r = AppState.moveFolder("demo", to: to)
        XCTAssertEqual(r["message"].s, "Demo is now at \(to). Back in the queue: #\(id). The studio has started working.")
        XCTAssertEqual(started.v, 1)
        XCTAssertTrue(try AppState.apps()[0]["trouble"].isNull)
    }

    func testTheWindowContinuesTheWorkWhenTheDiskIsBack() throws {
        let started = Locked(0), id = try queue(), away = try moved(to: "unplugged")
        Decide.starter = { started.withValue { $0 += 1 } }
        _ = try Scheduler(maxParallel: 1, runner: { _ in }).tick(wait: true)
        try FileManager.default.moveItem(atPath: away, toPath: repo)
        try AppState.resumeFolders()
        try AppState.resumeFolders()
        let w = try XCTUnwrap(try DB.work(id))
        XCTAssertEqual([w["state"].s, w["blocker"].s, w["next_action"].s], ["queued", "", ""])
        XCTAssertEqual(started.v, 1)
    }

    func testCommandLine() throws {
        let to = try moved(to: "disk/repos/demo")
        AppFolder.places = { [tmp] in [Files.join(tmp, "disk")] }
        let line = "app demo: The folder \(repo) does not exist any more. Choose where it is now on the app's page, "
            + "or run `studio folder demo --moved PATH`. Found: \(to)"
        let before = CLI.main(["doctor"]).out
        XCTAssertTrue(before.hasPrefix("FAIL") && before.contains(line), before)
        XCTAssertTrue(CLI.main(["folder", "demo"]).out.hasPrefix("FAIL: pass --shared, --separate or --moved PATH"))
        XCTAssertEqual(CLI.main(["folder", "demo", "--moved", to]).out, "OK: demo is now at \(to)\n")
        XCTAssertFalse(CLI.main(["doctor"]).out.contains("app demo:"))
    }
}
