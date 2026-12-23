// The code behind a chart step: a check's commit and log, a stage's commits by agent-step time window.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class CodeViewTests: Base {
    func testCheckAndStageCode() throws {
        let p = try Projects.new("Demo", parent: tmp, scaffold: false)
        let repo = p["workdir"].s
        func git(_ a: String...) { _ = Sh.run(["git", "-C", repo, "-c", "user.email=t@t", "-c", "user.name=t"] + a) }
        if !Files.exists(Files.join(repo, ".git")) { git("init", "-q") }
        try Files.write(Files.join(repo, "App", "Game.swift"), "let speed = 1\n")
        git("add", "-A"); git("commit", "-qm", "add game")
        let t0 = now()
        try Files.write(Files.join(repo, "App", "Game.swift"), "let speed = 2\n")
        git("add", "-A"); git("commit", "-qm", "faster")
        let sha = Git.run(repo, "rev-parse", "HEAD")
        let log = Files.join(tmp, "build.log")
        try Files.write(log, "BUILD SUCCEEDED\n")
        try DB.x("INSERT INTO evidence(ts,project,kind,check_name,target,result,summary,log_path,commit_sha) VALUES(?,?,?,?,?,?,?,?,?)",
                 now(), "demo", "mac", "build", "macOS", "pass", "ok", log, sha)
        let ev = try XCTUnwrap(DB.one("SELECT id FROM evidence ORDER BY id DESC"))["id"].int
        let c = try AppState.code("demo", ["kind": "check", "evidence": .int(ev)])
        XCTAssertEqual(c["commits"].arr.map { $0["subject"].s }, ["faster"])
        XCTAssertEqual(c["files"][0]["path"].s, "App/Game.swift")
        XCTAssertEqual([c["files"][0]["add"].int, c["files"][0]["del"].int], [1, 1])
        XCTAssertTrue(c["diff"].s.contains("+let speed = 2"))
        XCTAssertEqual(c["log"].s.trimmed, "BUILD SUCCEEDED")

        let w = try Projects.enqueue("demo", "feature", "go faster")
        try DB.x("INSERT INTO steps(work_id,project,node,role,provider,model,state,started,ended,summary) VALUES(?,?,?,?,?,?,?,?,?,?)",
                 w, "demo", "build", "apple_engineering", "claude", "sonnet", "done", t0 - 1, now() + 1, "made it faster")
        let s = try AppState.code("demo", ["kind": "stage", "work": .int(w), "key": "build"])
        XCTAssertTrue(s["commits"].arr.contains { $0["subject"].s == "faster" })
        XCTAssertTrue(s["agent"].s.contains("made it faster"))
        // what the studio saves of the folder while it works is nobody's commit
        try Files.write(Files.join(repo, "App", "Game.swift"), "let speed = 3\n")
        try OwnerEdits.begin(p, work: w); try Files.write(Files.join(repo, "App", "Game.swift"), "let speed = 40\n")
        try OwnerEdits.undo(p, ["App/Game.swift"], work: w)
        OwnerEdits.end(p, work: w)
        checkedGit(repo, "update-index", "--assume-unchanged", "App/Game.swift"); try Files.write(Files.join(repo, "App/Game.swift"), "my server\n")
        _ = try Restore.save(repo: repo, withApp: false)
        XCTAssertEqual(Git.run(repo, "for-each-ref", "refs/studio-start", "refs/studio-left", "refs/studio-undone", "refs/studio-restore", "refs/tags/restore").lines.count, 5)
        XCTAssertEqual(try AppState.code("demo", ["kind": "stage", "work": .int(w), "key": "build"])["commits"].arr.map { $0["sha"].s }, s["commits"].arr.map { $0["sha"].s })
        let none = try AppState.code("demo", ["kind": "stage", "work": .int(w), "key": "qa"])
        XCTAssertTrue(none["commits"].arr.isEmpty)
        XCTAssertThrowsError(try AppState.code("demo", ["kind": "check", "evidence": 99999]))
    }

    /// The window finds a file's part of the diff by its name, so both must have the same one.
    func testARenamedFileAndOneWithAnyNameAreFoundInTheDiff() throws {
        let repo = try Projects.new("Demo", parent: tmp, scaffold: false)["workdir"].s
        func git(_ a: String...) { _ = Sh.run(["git", "-C", repo, "-c", "user.email=t@t", "-c", "user.name=t"] + a) }
        if !Files.exists(Files.join(repo, ".git")) { git("init", "-q") }
        try Files.write(Files.join(repo, "App", "Old.swift"), (1...20).map { "let a\($0) = \($0)\n" }.joined())
        try Files.write(Files.join(repo, "App", "Übersicht.swift"), "let b = 1\n")
        git("add", "-A"); git("commit", "-qm", "one")
        git("mv", "App/Old.swift", "App/New.swift")
        try Files.write(Files.join(repo, "App", "New.swift"), (1...20).map { "let a\($0) = \($0 == 7 ? 70 : $0)\n" }.joined())
        try Files.write(Files.join(repo, "App", "Übersicht.swift"), "let b = 2\n")
        git("add", "-A"); git("commit", "-qm", "two")
        try DB.x("INSERT INTO evidence(ts,project,kind,check_name,target,result,commit_sha) VALUES(?,?,?,?,?,?,?)", now(), "demo", "mac", "build", "macOS", "pass", Git.run(repo, "rev-parse", "HEAD"))
        let c = try AppState.code("demo", ["kind": "check", "evidence": try XCTUnwrap(DB.one("SELECT id FROM evidence ORDER BY id DESC"))["id"]])
        XCTAssertEqual(c["files"].arr.map { "\($0["path"].s) +\($0["add"].int) -\($0["del"].int)" }, ["App/New.swift +1 -1", "App/Übersicht.swift +1 -1"])
        for f in c["files"].arr { XCTAssertTrue(c["diff"].s.components(separatedBy: "\n").contains { $0.hasPrefix("diff --git ") && $0.hasSuffix(" b/\(f["path"].s)") }, f["path"].s) }
    }
}
