// Restore points: snapshot keeps uncommitted + untracked files without touching the checkout; back restores them and is undoable.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainBackends
import Foundation
@testable import StudioCore
import XCTest

final class RestoreTests: Base {

    func testListIsNewestFirstAndKeepsPointMetadata() throws {
        for (name, note, auto, saved, at) in [
            // Names can sort differently when two saves occur in the same second; `at` is authoritative.
            ("20260101-120000-ff", "", false, ["code", "data", "config"], 1.0),
            ("20260101-120000-aa", "before update", true, ["code", "app"], 2.0)
        ] {
            let dir = Files.join(Restore.dir(), name)
            try Files.mkdir(dir)
            let meta: JSON = ["name": J(name), "note": J(note), "repo": J("/tmp/Demo"),
                              "auto": .bool(auto), "saved": J(saved), "at": .double(at)]
            try Files.write(Files.join(dir, "meta.json"), meta.dump(indent: 1))
        }

        let points = Restore.list()
        XCTAssertEqual(points.map { $0["name"].s }, ["20260101-120000-aa", "20260101-120000-ff"])
        XCTAssertEqual(points[0]["note"].s, "before update")
        XCTAssertTrue(points[0]["auto"].truthy)
        XCTAssertEqual(points[0]["repo"].s, "/tmp/Demo")
        XCTAssertEqual(points[1]["saved"].strings, ["code", "data", "config"])
    }

    // The studio took an app without a folder for its own source when it was started there, and each work item left a tag in it. Tests did that.
    func testAnAppWithoutAFolderIsNotTheStudiosOwnSource() throws {
        let source = try gitRepo("source"), here = FileManager.default.currentDirectoryPath
        try Files.write(Files.join(source, "studio", "app", "Package.swift"), "")
        XCTAssertTrue(Restore.isSelf(source))
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(source))
        defer { _ = FileManager.default.changeCurrentDirectoryPath(here) }
        XCTAssertFalse(Restore.isSelf(""))
    }

    func testSaveRestoreUndo() throws {
        let repo = try gitRepo()
        try "1".write(toFile: Files.join(repo, "a.txt"), atomically: true, encoding: .utf8)
        checkedGit(repo, "add", "."); checkedGit(repo, "commit", "-qm", "a")
        let head = Git.head(repo)
        try "edit".write(toFile: Files.join(repo, "a.txt"), atomically: true, encoding: .utf8)     // uncommitted
        try "new".write(toFile: Files.join(repo, "u.txt"), atomically: true, encoding: .utf8)      // untracked
        let m = try Restore.save(repo: repo, note: "t", withApp: false)
        XCTAssertEqual(Git.head(repo), head)                                                     // checkout untouched
        XCTAssertEqual(Set(Git.changed(repo)), ["a.txt", "u.txt"])
        XCTAssertTrue(m["saved"].strings.contains("data"))
        XCTAssertEqual(Restore.list().first?["name"].s, m["name"].s)                          // immediately visible to `studio restore list`
        XCTAssertFalse(Restore.isSelf(repo))

        try "bad".write(toFile: Files.join(repo, "a.txt"), atomically: true, encoding: .utf8)     // a breaking change, committed
        try FileManager.default.removeItem(atPath: Files.join(repo, "u.txt"))
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "bad")
        let (_, lines) = try Restore.restore(m["name"].s, app: false)
        XCTAssertEqual(Git.head(repo), head)
        XCTAssertEqual(Files.read(Files.join(repo, "a.txt")), "edit")
        XCTAssertEqual(Files.read(Files.join(repo, "u.txt")), "new")
        XCTAssertEqual(Set(Git.changed(repo)), ["a.txt", "u.txt"])                               // uncommitted again

        let undo = Restore.list().first { $0["note"].s.hasPrefix("before restoring") }!          // the restore is undoable
        XCTAssertTrue(lines[0].contains(undo["name"].s))
        _ = try Restore.restore(undo["name"].s, app: false)
        XCTAssertEqual(Files.read(Files.join(repo, "a.txt")), "bad")
        XCTAssertEqual(Restore.list().count, 3)
    }

    /// A restore point with edits to files that the owner told git to leave alone; one of them they deleted. After it, more edits on
    /// another branch. `first` is a point from before the files.
    private func leftAlone() throws -> (repo: String, first: String, point: String, state: () -> [String]) {
        let repo = try gitRepo(), files = ["a.txt", "assumed.cfg", "skipped \"é\".cfg", "unused.cfg"]
        let first = try Restore.save(repo: repo, withApp: false)["name"].s
        func put(_ texts: String...) throws { for (f, t) in zip(files, texts) { try Files.write(Files.join(repo, f), t) } }
        try put("1", "example", "example", "example")
        checkedGit(repo, "add", "."); checkedGit(repo, "commit", "-qm", "a")
        checkedGit(repo, "update-index", "--assume-unchanged", files[1]); checkedGit(repo, "update-index", "--skip-worktree", files[2], files[3])
        try FileManager.default.removeItem(atPath: Files.join(repo, files[3]))
        try put("1", "my server", "my key")
        let point = try Restore.save(repo: repo, withApp: false)["name"].s
        checkedGit(repo, "checkout", "-qb", "other")
        try put("2", "my server", "my key"); checkedGit(repo, "commit", "-qam", "b")
        try put("3", "new server", "new key")
        return (repo, first, point, { files.map { Files.read(Files.join(repo, $0)) ?? "" } + Git.changed(repo) + Git.names(repo, "ls-files", "-v").map { String($0.prefix(1)) } })
    }

    // Git refused to go back over such an edit, so the point was of no use, or took it away without a word.
    func testGoingBackCoversFilesThatGitWasToldToLeaveAlone() throws {
        let (repo, first, point, state) = try leftAlone(), before = state()
        XCTAssertEqual(before, ["3", "new server", "new key", "", "a.txt", "H", "h", "S", "S"])
        _ = try Restore.restore(point, app: false)
        XCTAssertEqual(state(), ["1", "my server", "my key", "", "H", "h", "S", "S"])
        XCTAssertNotEqual(Git.run(repo, "branch", "--show-current"), "other")
        _ = try Restore.restore(try XCTUnwrap(Restore.list().first { $0["note"].s.hasPrefix("before restoring") })["name"].s, app: false)
        XCTAssertEqual(state(), before)
        _ = try Restore.restore(first, app: false)                                      // there the files do not exist, so git has nothing to mark
        XCTAssertEqual(state(), ["", "", "", ""])
        _ = try Restore.restore(point, app: false)
        XCTAssertEqual(state().prefix(3) + state().suffix(4), ["1", "my server", "my key", "H", "h", "S", "H"])     // the deleted one is back, as committed
        XCTAssertEqual(Git.changed(repo), [])
    }

    func testAPointWithSuchFilesFollowsAMovedFolder() throws {
        let (repo, _, point, _) = try leftAlone(), new = Files.join(tmp, "moved")
        try FileManager.default.moveItem(atPath: repo, toPath: new)
        Restore.moved(from: repo, to: new)
        XCTAssertEqual(Set(Restore.list().map { $0["repo"].s }), [new])
        _ = try Restore.restore(point, app: false)
        XCTAssertEqual(Files.read(Files.join(new, "assumed.cfg")), "my server")
    }

    // Such an edit is often a password or a server. The point keeps it, but not in its tag: `--push` and `git push --tags` send that.
    func testATagLeavesOutWhatGitWasToldToLeaveAlone() throws {
        let (repo, _, _, _) = try leftAlone(), origin = Files.join(tmp, "origin.git"), files = ["a.txt", "assumed.cfg", "skipped \"é\".cfg", "unused.cfg"]
        checkedGit(tmp, "init", "-q", "--bare", origin); checkedGit(repo, "remote", "add", "origin", origin)
        let m = try Restore.save(repo: repo, push: true, withApp: false), tag = m["tag"].s
        XCTAssertTrue(m["pushed"].truthy)
        for r in [repo, origin] { XCTAssertEqual(files.map { Git.run(r, "show", "\(tag):\($0)") }, ["3", "example", "example", "example"]) }
        XCTAssertEqual(files.map { Git.run(repo, "show", "refs/studio-restore/\(m["name"].s):\($0)") }, ["3", "new server", "new key", "example"])
        XCTAssertEqual(Git.run(origin, "for-each-ref", "--format=%(refname)"), "refs/tags/\(tag)")
        for _ in 0...Restore.keepAuto { _ = try Restore.save(repo: repo, auto: true, withApp: false) }                       // the oldest one goes, with its commit
        XCTAssertEqual(Git.run(repo, "for-each-ref", "refs/studio-restore").lines.count, 2 + Restore.keepAuto)
        try FileManager.default.removeItem(atPath: origin)
        let r = CLI.main(["restore", "save", repo, "--push", "--no-app"])
        XCTAssertNotEqual(r.code, 0)
        XCTAssertTrue(r.out.contains(" saved (") && r.out.contains("but not pushed: "), r.out)
    }

    func testRecoveryScriptCoversFilesThatGitWasToldToLeaveAlone() throws {
        let (repo, first, point, state) = try leftAlone(), run = try recovery().run
        try Files.write(Files.join(repo, "later.cfg"), "example"); checkedGit(repo, "add", "later.cfg"); checkedGit(repo, "commit", "-qm", "later", "later.cfg")
        checkedGit(repo, "update-index", "--assume-unchanged", "later.cfg")            // the point does not know this one
        try Files.write(Files.join(repo, "later.cfg"), "my password")
        let r = run(point, "--code")
        XCTAssertTrue(r.ok, r.text)
        XCTAssertEqual(state(), ["1", "my server", "my key", "", "H", "h", "S", "S"])
        XCTAssertEqual(Git.run(repo, "tag", "--list", "restore/manual-*"), "")         // tags get pushed
        let kept = Git.run(repo, "for-each-ref", "--format=%(refname)", "refs/studio-restore/manual-*")
        XCTAssertEqual(["a.txt", "assumed.cfg", "skipped \"é\".cfg", "later.cfg"].map { Git.run(repo, "show", "\(kept):\($0)") }, ["3", "new server", "new key", "my password"])
        XCTAssertTrue(run(first, "--code").ok)
        XCTAssertEqual(state(), ["", "", "", ""])
        XCTAssertTrue(run(point, "--code").ok)
        XCTAssertEqual(state(), ["1", "my server", "my key", "example", "H", "h", "S", "H"])
        try Files.write(Files.join(repo, ".git/index.lock"), "")                       // another git is busy: the script stops before it changes anything
        XCTAssertFalse(run(point, "--code").ok)
        try FileManager.default.removeItem(atPath: Files.join(repo, ".git/index.lock"))
        XCTAssertEqual(state(), ["1", "my server", "my key", "example", "H", "h", "S", "H"])
        // It fails half-way, here because the branch is gone. The edits must still be left alone, or the next commit would have them.
        checkedGit(repo, "branch", "-m", "renamed"); checkedGit(repo, "checkout", "-q", "-f", "other")
        XCTAssertFalse(run(point, "--code").ok)
        XCTAssertEqual(Git.names(repo, "ls-files", "-v").map { String($0.prefix(1)) }, ["H", "h", "H", "S", "H"])          // later.cfg, the third, is new here
    }

    /// A repo with one commit and a restore point that holds the marker "saved"; then enough later writes to move the
    /// write-ahead log into studio.db, and the marker "changed".
    private func changedSincePoint() throws -> String {
        let repo = try gitRepo()
        try "1".write(toFile: Files.join(repo, "a.txt"), atomically: true, encoding: .utf8)
        checkedGit(repo, "add", "."); checkedGit(repo, "commit", "-qm", "a")
        try DB.kvSet("marker", "saved")
        try Config.set("work_token_budget", 111)
        try DB.audit("before.point")
        let name = try Restore.save(repo: repo, withApp: false)["name"].s
        for batch in 0..<30 {
            try DB.tx { for i in 0..<100 { try DB.kvSet("later.\(batch).\(i)", J(String(repeating: "x", count: 200))) } }
        }
        try DB.kvSet("marker", "changed")
        try Config.set("work_token_budget", 222)
        return name
    }

    private func laterRows() throws -> Int { try DB.one("SELECT count(*) n FROM kv WHERE key LIKE 'later.%'")?["n"].int ?? -1 }

    func testDataGoesBackIntoADatabaseThatIsOpen() throws {
        let name = try changedSincePoint()
        let app = try Conn(path: Config.dbPath())                                   // the app holds its own connection during a restore
        let (_, lines) = try Restore.restore(name, code: false, app: false, data: true)
        XCTAssertEqual(lines.last, "data: studio.db and config.json restored")
        XCTAssertEqual(try DB.kvGet("marker"), "saved")                             // through the connection that was open all along
        XCTAssertEqual(try laterRows(), 0)
        XCTAssertEqual(Config.get("work_token_budget").int, 111)
        XCTAssertTrue(app.exec("INSERT INTO kv(key,value) VALUES('app','1')"), app.errorMessage)
        let reopened = SQLiteDatabase(path: { Config.dbPath() }, prepare: { _ in })   // as after restarting the app
        XCTAssertEqual(try reopened.one("PRAGMA integrity_check")?["integrity_check"].s, "ok")
        XCTAssertEqual(try reopened.get("marker"), "saved")
        XCTAssertTrue(try DB.auditVerify().ok)
        XCTAssertEqual(Security.mode(Config.dbPath()) & 0o077, 0)
        XCTAssertEqual(Security.mode(Files.join(Config.home(), "config.json")) & 0o077, 0)

        let undo = try XCTUnwrap(Restore.list().first { $0["note"].s.hasPrefix("before restoring") })
        _ = try Restore.restore(undo["name"].s, code: false, app: false, data: true)
        XCTAssertEqual(try DB.kvGet("marker"), "changed")
        XCTAssertEqual(try laterRows(), 3000)
        XCTAssertEqual(Config.get("work_token_budget").int, 222)
    }

    func testDataIsRefusedBeforeAnythingChangesWhenThePointHasNone() throws {
        let name = try changedSincePoint(), points = Restore.list().count
        try FileManager.default.removeItem(atPath: Files.join(Restore.dir(), name, "studio.db"))
        XCTAssertThrowsError(try Restore.restore(name, app: false, data: true)) { XCTAssertTrue("\($0)".contains("has no studio data"), "\($0)") }
        XCTAssertEqual(try DB.kvGet("marker"), "changed")
        XCTAssertEqual(Restore.list().count, points)
    }

    /// A full disk leaves an empty or cut-off studio.db behind. Restoring it would empty the live database.
    private func cutOffDataCopy(_ name: String) throws {
        let dir = Files.join(Restore.dir(), name), meta = Files.join(dir, "meta.json")
        var m = try XCTUnwrap(JSON.parse(Files.read(meta)))
        m["saved"] = J(m["saved"].strings.filter { $0 != "data" })
        try Files.write(meta, m.dump())
        try Files.write(Files.join(dir, "studio.db"), "")
    }

    func testAnUnfinishedCopyIsNotRestored() throws {
        let name = try changedSincePoint(), points = Restore.list().count
        try cutOffDataCopy(name)
        XCTAssertThrowsError(try Restore.restore(name, code: false, app: false, data: true)) { XCTAssertTrue("\($0)".contains("has no studio data"), "\($0)") }
        XCTAssertEqual(try DB.kvGet("marker"), "changed")
        XCTAssertEqual(Restore.list().count, points)
    }

    func testDataStaysWhileWorkRunsAndNoLeaseComesBack() throws {
        let work = try project(), name = try changedSincePoint()
        try project("other")
        XCTAssertTrue(try DB.leaseAcquire("repo:demo", "work:\(work)"))
        let points = Restore.list().count
        XCTAssertThrowsError(try Restore.restore(name, code: false, app: false, data: true)) { XCTAssertTrue("\($0)".contains("work is running on demo"), "\($0)") }
        XCTAssertEqual(try DB.kvGet("marker"), "changed")
        XCTAssertEqual(Restore.list().count, points)
        XCTAssertEqual(try DB.q("SELECT resource FROM leases").map { $0["resource"].s }, ["repo:demo"])     // the other app can work again

        let during = try Restore.save(repo: Files.join(tmp, "repo"), withApp: false)["name"].s              // as before each work item
        try DB.leaseRelease("repo:demo", "work:\(work)")
        _ = try Restore.restore(name, code: false, app: false, data: true)
        XCTAssertEqual(try DB.kvGet("marker"), "saved")
        let undo = try XCTUnwrap(Restore.list().first { $0["note"].s.hasPrefix("before restoring") })["name"].s
        for point in [undo, during] {                                               // both were saved while a lease was held
            _ = try Restore.restore(point, code: false, app: false, data: true)
            XCTAssertEqual(try DB.kvGet("marker"), "changed")
            XCTAssertTrue(try DB.q("SELECT * FROM leases").isEmpty, point)
        }
    }

    /// Both would prepare their copy in the same file. No app is adopted here, so there is no work lease that keeps the second one out.
    func testTwoDataRestoresDoNotOverlap() throws {
        let name = try changedSincePoint()
        func refused(_ when: String) {
            XCTAssertThrowsError(try Restore.restore(name, code: false, app: false, data: true), when) { XCTAssertTrue("\($0)".contains("another restore"), "\($0)") }
        }
        try Restore.holdWork {
            refused("before the database is replaced")
            XCTAssertEqual(try DB.kvGet("marker"), "changed")
            try Restore.replaceDatabase(with: Restore.prepareDatabase(Files.join(Restore.dir(), name, "studio.db")))
            XCTAssertEqual(try DB.kvGet("marker"), "saved")
            refused("after it, while config.json is still the old one")
        }
        XCTAssertTrue(try DB.q("SELECT * FROM leases").isEmpty)
        _ = try Restore.restore(name, code: false, app: false, data: true)
    }

    /// Give a remote app a sign-in and pair a phone, without the two flows (RemoteTests and ChatBotTests cover them).
    private func grantAccess(_ app: String) throws {
        try DB.kvSet(Remote.key, ["clients": .object([app: ["name": J(app), "created": .double(now())]]),
                                  "tokens": .object([sha256Hex("token of \(app)"): ["client": J(app), "kind": "access", "exp": .double(now() + 3600)]])])
        try DB.kvSet(ChatBot.kvKey, ["bot": "demo_studio_bot", "user_id": 42, "chat_id": 42, "username": "owner"])
    }
    private func signedIn(_ app: String) throws -> Bool {
        try Remote.client(.init(method: "GET", path: "/", query: [:], headers: ["authorization": "Bearer token of \(app)"], body: Data())) != nil
    }

    func testDataDoesNotBringWithdrawnAccessBack() throws {
        try grantAccess("lost laptop")
        let name = try changedSincePoint()
        try Remote.revoke(nil)
        try ChatBot.unpair()
        _ = try Restore.restore(name, code: false, app: false, data: true)
        XCTAssertEqual(try DB.kvGet("marker"), "saved")
        XCTAssertFalse(try signedIn("lost laptop"))
        XCTAssertFalse(ChatBot.status()["paired"].truthy)

        try grantAccess("new laptop")                                               // and today's access is not lost to an older point
        _ = try Restore.restore(name, code: false, app: false, data: true)
        XCTAssertTrue(try signedIn("new laptop"))
        XCTAssertTrue(ChatBot.status()["paired"].truthy)
    }

    /// The owner revokes an app and unpairs the phone in one process while another one restores data.
    func testAccessWithdrawnDuringTheRestoreStaysWithdrawn() throws {
        try grantAccess("lost laptop")
        let name = try changedSincePoint(), inside = DispatchSemaphore(value: 0), done = expectation(description: "withdrawn")
        let prepared = try Restore.prepareDatabase(Files.join(Restore.dir(), name, "studio.db"))
        Thread.detachNewThread {
            do {
                try DB.tx {
                    try Remote.revoke(nil)
                    try ChatBot.unpair()
                    inside.signal()
                    usleep(300_000)
                }
            } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        inside.wait()
        try Restore.replaceDatabase(with: prepared)                                 // waits for that transaction to end
        wait(for: [done], timeout: 10)
        XCTAssertEqual(try DB.kvGet("marker"), "saved")
        XCTAssertFalse(try signedIn("lost laptop"))
        XCTAssertFalse(ChatBot.status()["paired"].truthy)
    }

    func testNothingChangesWhenTheCopyCannotBePrepared() throws {
        let name = try changedSincePoint(), file = Files.join(tmp, "repo", "a.txt")
        try Files.write(file, "2")
        try Files.write(Files.join(Restore.dir(), name, "studio.db"), String(repeating: "not a database ", count: 100))
        XCTAssertThrowsError(try Restore.restore(name, app: false, data: true)) { XCTAssertTrue("\($0)".contains("file is not a database"), "\($0)") }
        XCTAssertEqual(Files.read(file), "2")
        XCTAssertEqual(try DB.kvGet("marker"), "changed")
        XCTAssertEqual(Files.ls(Config.home()).filter { $0.contains("restoring") }, [])
    }

    /// What is left when the Mac loses power while a copy is prepared: a journal that SQLite applies to the next file of that name.
    private func leaveJournal(in studio: String) throws {
        let other = Files.join(tmp, "other.db"), left = Files.join(studio, "studio.db.restoring-journal"), c = try Conn(path: other) { _ in }
        XCTAssertTrue(c.exec("""
            PRAGMA journal_mode=DELETE; PRAGMA cache_size=1; PRAGMA cache_spill=1; DROP TABLE IF EXISTS t; CREATE TABLE t(x);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<2000) INSERT INTO t SELECT hex(randomblob(100)) FROM n;
            BEGIN; UPDATE t SET x=hex(randomblob(100))
            """), c.errorMessage)
        try FileManager.default.copyItem(atPath: other + "-journal", toPath: left)
        XCTAssertEqual(FileManager.default.contents(atPath: left)?.first, 0xd9, "SQLite ignores a journal without its header")
        XCTAssertTrue(c.exec("ROLLBACK"))
    }

    func testALeftoverJournalDoesNotReachTheNextCopy() throws {
        let name = try changedSincePoint(), (studio, run) = try recovery()
        try leaveJournal(in: Config.home())
        _ = try Restore.restore(name, code: false, app: false, data: true)
        XCTAssertEqual(try DB.kvGet("marker"), "saved")
        try leaveJournal(in: studio)
        let r = run(name, "--data")
        XCTAssertTrue(r.ok, r.text)
        XCTAssertEqual(try SQLiteDatabase(path: { Files.join(studio, "studio.db") }, prepare: { _ in }).get("marker"), "saved")
        XCTAssertEqual(Files.ls(studio).filter { $0.contains("restoring") }, [])
    }

    /// Run the recovery script for a second home, so this process's database stays apart: `studio` is its data folder.
    private func recovery() throws -> (studio: String, run: (String...) -> ShResult) {
        let script = FrameworkBoundaryTests.root.appendingPathComponent("restore_app.sh").path
        let home = Files.join(tmp, "crashed"), stub = Files.join(tmp, "bin")
        try Files.mkdir(Files.join(home, "studio")); try Files.mkdir(stub)
        try FileManager.default.copyItem(atPath: Restore.dir(), toPath: Files.join(home, "backups"))
        try Files.write(Files.join(stub, "pgrep"), "#!/bin/sh\nexit 1\n")              // the developer's own Game Studio may be running
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(stub, "pgrep"))
        var vars = environment()
        vars.merge(["GAME_STUDIO_HOME": home, "HOME": Files.join(tmp, "home"), "PATH": stub + ":" + (vars["PATH"] ?? "/usr/bin:/bin")]) { $1 }
        return (Files.join(home, "studio"), { [vars] args in Sh.run(["bash", script] + args, env: vars) })
    }

    func testRecoveryScriptLeavesAccessOut() throws {
        try project()
        try grantAccess("lost laptop")
        XCTAssertTrue(try DB.leaseAcquire("repo:demo", "work:1"))
        let name = try changedSincePoint(), (studio, run) = try recovery()
        let r = run(name, "--data")
        XCTAssertTrue(r.ok, r.text)
        setenv("GAME_STUDIO_HOME", (studio as NSString).deletingLastPathComponent, 1)    // read the result as the studio does; Base puts it back
        XCTAssertEqual(try DB.kvGet("marker"), "saved")
        XCTAssertFalse(try signedIn("lost laptop"))
        XCTAssertFalse(ChatBot.status()["paired"].truthy)
        XCTAssertEqual(ChatBot.load()["bot"].s, "demo_studio_bot")                       // a new pairing code is enough
        XCTAssertTrue(try DB.q("SELECT * FROM leases").isEmpty)
        XCTAssertEqual(Files.ls(studio).filter { $0.contains("restoring") }, [])
    }

    // build_app.sh --install keeps the data beside the app it replaces, without a meta.json. The app that is replaced can still have its former name.
    func testRecoveryScriptPutsThePreviousAppBackWithItsData() throws {
        let name = try changedSincePoint(), previous = Files.join(Restore.dir(), "previous-app")
        try Files.mkdir(Files.join(previous, "Game Studio.app", "Contents"))
        try FileManager.default.copyItem(atPath: Files.join(Restore.dir(), name, "studio.db"), toPath: Files.join(previous, "studio.db"))
        let (studio, run) = try recovery()
        XCTAssertTrue(run("list").out.contains("previous   the app replaced by the last install, with its data\n"))
        let r = run("previous", "--data")
        XCTAssertTrue(r.ok, r.text)
        XCTAssertEqual(try SQLiteDatabase(path: { Files.join(studio, "studio.db") }, prepare: { _ in }).get("marker"), "saved")
        XCTAssertEqual(Files.ls(Files.join(tmp, "home", "Applications")), ["Azarga.app"])
        XCTAssertTrue(Files.isDir(Files.join(tmp, "home", "Applications", "Azarga.app", "Contents")))
    }

    func testRecoveryScriptRefusesAnUnfinishedCopy() throws {
        let name = try changedSincePoint()
        try cutOffDataCopy(name)
        let (studio, run) = try recovery(), r = run(name, "--data")
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.out.contains("has no studio data"), r.text)
        XCTAssertEqual(Files.ls(studio), [])
    }

    /// Every command and the window said only "schema: file is not a database". The answer names the way back, which has to work on such a file.
    func testADamagedDatabaseSaysHowToPutACopyBack() throws {
        let name = try changedSincePoint(), (studio, run) = try recovery()
        setenv("GAME_STUDIO_HOME", (studio as NSString).deletingLastPathComponent, 1)       // Base puts it back
        try Files.write(Files.join(studio, "studio.db"), String(repeating: "not a database. ", count: 500))
        XCTAssertThrowsError(try DB.kvGet("marker")) { XCTAssertTrue("\($0)".contains("studio.db is damaged") && "\($0)".contains("backups/restore_app.sh list"), "\($0)") }
        let found = try Diag.triage()                                                       // the window showed "0 problems"
        XCTAssertEqual(found.map(\.level), [0])
        XCTAssertTrue(found[0].title.contains("backups/restore_app.sh list"), found[0].title)
        let r = run(name, "--data")
        XCTAssertTrue(r.ok, r.text)
        XCTAssertEqual(try DB.kvGet("marker"), "saved")
    }

    func testRecoveryScriptKeepsRowsACrashLeftInTheLog() throws {
        let name = try changedSincePoint(), (studio, run) = try recovery()
        XCTAssertTrue(try DB.x("UPDATE kv SET value='\"in the log\"' WHERE key='marker'").changes == 1)
        for f in ["studio.db", "studio.db-wal"] { try FileManager.default.copyItem(atPath: Files.join(Config.home(), f), toPath: Files.join(studio, f)) }
        func marker(_ path: String) throws -> String { try SQLiteDatabase(path: { path }, prepare: { _ in }).get("marker").s }

        try withExtendedLifetime(Conn(path: Files.join(studio, "studio.db"))) {        // the phone service still has it open
            let refused = run(name, "--data")
            XCTAssertFalse(refused.ok); XCTAssertTrue(refused.out.contains("studio.db is open in process"), refused.text)
        }
        // that connection closed cleanly, which empties the log; put the crashed state back
        for f in ["studio.db", "studio.db-wal"] {
            try? FileManager.default.removeItem(atPath: Files.join(studio, f))
            try FileManager.default.copyItem(atPath: Files.join(Config.home(), f), toPath: Files.join(studio, f))
        }
        let r = run(name, "--data")
        XCTAssertTrue(r.ok, r.text)
        XCTAssertEqual(try marker(Files.join(studio, "studio.db")), "saved")
        let kept = try XCTUnwrap(Files.ls(studio).first { $0.hasPrefix("studio.db.before-restore-") && !$0.hasSuffix("-wal") })
        XCTAssertEqual(try marker(Files.join(studio, kept)), "in the log")
        XCTAssertFalse(run("previous", "--data").ok)
    }
}
