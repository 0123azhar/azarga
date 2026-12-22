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

    /// A repo with one commit and a restore point that holds the marker "saved"; then enough later writes to move the
    /// write-ahead log into studio.db, and the marker "changed".
    private func changedSincePoint() throws -> String {
        let repo = try gitRepo()
        try "1".write(toFile: Files.join(repo, "a.txt"), atomically: true, encoding: .utf8)
        checkedGit(repo, "add", "."); checkedGit(repo, "commit", "-qm", "a")
        try DB.kvSet("marker", "saved")
        Config.set("work_token_budget", 111)
        try DB.audit("before.point")
        let name = try Restore.save(repo: repo, withApp: false)["name"].s
        for batch in 0..<30 {
            try DB.tx { for i in 0..<100 { try DB.kvSet("later.\(batch).\(i)", J(String(repeating: "x", count: 200))) } }
        }
        try DB.kvSet("marker", "changed")
        Config.set("work_token_budget", 222)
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

    func testRecoveryScriptKeepsRowsACrashLeftInTheLog() throws {
        let name = try changedSincePoint(), script = FrameworkBoundaryTests.root.appendingPathComponent("restore_app.sh").path
        let crashed = Files.join(tmp, "crashed"), stub = Files.join(tmp, "bin")        // a second home, so this process's database stays apart
        try Files.mkdir(Files.join(crashed, "studio")); try Files.mkdir(stub)
        try FileManager.default.copyItem(atPath: Restore.dir(), toPath: Files.join(crashed, "backups"))
        XCTAssertTrue(try DB.x("UPDATE kv SET value='\"in the log\"' WHERE key='marker'").changes == 1)
        for f in ["studio.db", "studio.db-wal"] { try FileManager.default.copyItem(atPath: Files.join(Config.home(), f), toPath: Files.join(crashed, "studio", f)) }
        try Files.write(Files.join(stub, "pgrep"), "#!/bin/sh\nexit 1\n")              // the developer's own Game Studio may be running
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(stub, "pgrep"))
        var vars = environment()
        vars.merge(["GAME_STUDIO_HOME": crashed, "HOME": Files.join(tmp, "home"), "PATH": stub + ":" + (vars["PATH"] ?? "/usr/bin:/bin")]) { $1 }
        func marker(_ path: String) throws -> String { try SQLiteDatabase(path: { path }, prepare: { _ in }).get("marker").s }

        let studio = Files.join(crashed, "studio")
        try withExtendedLifetime(Conn(path: Files.join(studio, "studio.db"))) {        // the phone service still has it open
            let refused = Sh.run(["bash", script, name, "--data"], env: vars)
            XCTAssertFalse(refused.ok); XCTAssertTrue(refused.out.contains("studio.db is open in process"), refused.text)
        }
        // that connection closed cleanly, which empties the log; put the crashed state back
        for f in ["studio.db", "studio.db-wal"] {
            try? FileManager.default.removeItem(atPath: Files.join(studio, f))
            try FileManager.default.copyItem(atPath: Files.join(Config.home(), f), toPath: Files.join(studio, f))
        }
        let r = Sh.run(["bash", script, name, "--data"], env: vars)
        XCTAssertTrue(r.ok, r.text)
        XCTAssertEqual(try marker(Files.join(studio, "studio.db")), "saved")
        let kept = try XCTUnwrap(Files.ls(studio).first { $0.hasPrefix("studio.db.before-restore-") && !$0.hasSuffix("-wal") })
        XCTAssertEqual(try marker(Files.join(studio, kept)), "in the log")
        let none = Sh.run(["bash", script, "previous", "--data"], env: vars)
        XCTAssertFalse(none.ok)
    }
}
