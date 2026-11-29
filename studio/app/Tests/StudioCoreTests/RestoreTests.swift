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

}
