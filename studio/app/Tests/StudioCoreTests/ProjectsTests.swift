// Port of tests/test_projects.py.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class ProjectsTests: Base {
    func git(_ dir: String, _ args: String...) -> String { Sh.run(["git", "-C", dir] + args).out }

    func ownerRepo() throws -> String {
        let r = Files.join(tmp, "owner")
        try Files.mkdir(r)
        _ = git(r, "init", "-q")
        try Files.write(Files.join(r, "a.txt"), "owner")
        _ = git(r, "add", "-A")
        XCTAssertTrue(Sh.run(["git", "-C", r, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"]).ok)
        try Files.write(Files.join(r, "wip.txt"), "uncommitted owner work")
        return r
    }

    func testDeletedAppCanBeAdoptedAgainWithItsHistory() throws {
        let r = try ownerRepo()
        _ = try Projects.adopt(r, "Sample Game")
        let w = try Projects.enqueue("sample-game", "feature", "kept")
        try Projects.setProjectState("sample-game", "paused")
        _ = try Projects.delete("sample-game")
        XCTAssertFalse(Projects.adoptCheck(r, "Other Name")["blockers"].strings.isEmpty)       // the repo is still tied to the deleted app
        let p = try Projects.adopt(r, "Sample Game")
        XCTAssertEqual(p["state"].s, "active")
        XCTAssertEqual(try DB.work(w)?["project"].s, "sample-game")
        XCTAssertThrowsError(try Projects.new("!!!", parent: tmp, scaffold: false))            // no usable name: nothing is created
    }

    func testAdoptUsesWorktreeAndLeavesOwnerCheckout() throws {
        let r = try ownerRepo()
        let before = git(r, "status", "--porcelain")
        let p = try Projects.adopt(r, "Sample Game", kind: "game", bundleId: "com.example.samplegame")
        XCTAssertNotEqual(p["workdir"].s, r)
        XCTAssertTrue(Files.exists(Files.join(p["workdir"].s, "a.txt")))
        XCTAssertFalse(Files.exists(Files.join(p["workdir"].s, "wip.txt")))
        XCTAssertEqual(git(p["workdir"].s, "branch", "--show-current").trimmed, "studio/sample-game")
        XCTAssertEqual(git(r, "status", "--porcelain"), before)
        XCTAssertNotEqual(git(r, "branch", "--show-current").trimmed, "studio/sample-game")
        let ws = try XCTUnwrap(JSON.parse(Files.read(p["workspace"].s)))
        XCTAssertEqual(ws["folders"].arr.map { $0["path"].s }, [r])                                  // the owner's checkout, never the studio worktree
        XCTAssertTrue(ws["settings"]["mcp"]["servers"]["studio-sample-game"]["args"].strings.isEmpty)       // engineer tools act on the worktree
        XCTAssertEqual(ws["settings"]["mcp"]["servers"]["game-studio"]["env"]["STUDIO_ACTOR"].s, "vscode")
        XCTAssertThrowsError(try Projects.adopt(r, "Sample Game"))
    }

    func testRemoveOnlyUnstartedOwnerWork() throws {
        _ = try Projects.new("Tiny Timer", parent: tmp, scaffold: false)
        try Projects.pauseAll()
        let id = try Projects.enqueue("tiny-timer", "feature", "auto")          // studio-made: not removable
        XCTAssertThrowsError(try Projects.setWorkState(id, "remove"))
        let mine = Int(AppState.enqueue("tiny-timer", "feature", "mine")["message"].s.filter(\.isNumber))!
        try DB.workSet(mine, ["state": "waiting_quota"])
        XCTAssertEqual(try Projects.setWorkState(mine, "remove"), "removed")
        XCTAssertNil(try DB.work(mine))
        let started = Int(AppState.enqueue("tiny-timer", "feature", "busy")["message"].s.filter(\.isNumber))!
        try DB.workSet(started, ["attempts": 1])
        XCTAssertThrowsError(try Projects.setWorkState(started, "remove"))
    }

    func testNewWithoutScaffold() throws {
        let p = try Projects.new("Tiny Timer", parent: tmp, scaffold: false)
        XCTAssertEqual(p["slug"].s, "tiny-timer")
        XCTAssertTrue(Sh.run(["git", "-C", p["workdir"].s, "rev-parse", "HEAD"]).ok)
        XCTAssertEqual(p["bundle_id"].s, "com.example.tinytimer")
        let (_, cmd) = try Projects.workspace("tiny-timer")
        XCTAssertEqual(Array(cmd[1...2]), ["-n", p["workspace"].s])
    }

    func testChatIds() throws {
        _ = try Projects.new("Chatty", parent: tmp, scaffold: false)
        let c = try Projects.chat("chatty", "claude")
        XCTAssertEqual(try Projects.chat("chatty", "claude")["id"], c["id"])           // stable
        XCTAssertEqual(c["resume"].strings, ["claude", "--resume", c["id"].s])
        XCTAssertTrue(try Projects.chat("chatty", "codex")["id"].isNull)
        XCTAssertEqual(try Projects.chat("chatty", "codex", sessionId: "thr_1")["resume"].strings, ["codex", "resume", "thr_1"])
    }

    func testQueueControls() throws {
        _ = try Projects.new("Q", parent: tmp, scaffold: false)
        let w = try Projects.enqueue("q", "feature", "Add settings")
        func assertPaused() {
            XCTAssertThrowsError(try Experts.control(w)) { e in
                guard case StudioError.paused = e else { return XCTFail("\(e)") }
            }
        }
        XCTAssertEqual(try Projects.setWorkState(w, "pause"), "paused")
        assertPaused()
        XCTAssertEqual(try Projects.setWorkState(w, "resume"), "queued")
        try Projects.pauseAll()
        assertPaused()
        try Projects.pauseAll(false)
        try Experts.control(w)
        try Projects.setProjectState("q", "cancelled")
        XCTAssertEqual(try DB.work(w)?["state"].s, "cancelled")
        XCTAssertThrowsError(try Experts.control(w)) { e in
            guard case StudioError.cancelled = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(try Projects.status("q")["projects"][0]["counts"], ["cancelled": 1])
        XCTAssertThrowsError(try Projects.enqueue("nope", "x", "y"))
    }

    func testDeactivateReactivateAndSafeDeleteKeepRepositoryAndHistory() throws {
        let p = try Projects.new("Retired App", parent: tmp, scaffold: false)
        let wid = try Projects.enqueue("retired-app", "feature", "keep this history")
        XCTAssertThrowsError(try Projects.delete("retired-app"))
        try Projects.setProjectState("retired-app", "paused")
        try Projects.setProjectState("retired-app", "active")
        XCTAssertEqual(try DB.project("retired-app")?["state"].s, "active")
        try Projects.setProjectState("retired-app", "paused")
        XCTAssertTrue(try Projects.delete("retired-app")["ok"].truthy)
        XCTAssertTrue(Files.exists(p["workdir"].s))
        XCTAssertNotNil(try DB.work(wid))
        XCTAssertEqual(try DB.project("retired-app")?["state"].s, "deleted")
        XCTAssertFalse(try AppState.apps().contains { $0["slug"].s == "retired-app" })
    }
}

final class ScaffoldTests: Base {
    func testNewSwiftProductIsScaffolded() throws {
        let p = try Projects.new("Pocket Pomodoro 2", platforms: ["ios", "ipados", "macos-appstore"], bundleId: "com.example.pp2", parent: tmp)
        let root = p["workdir"].s
        for rel in ["App.xcodeproj/project.pbxproj", "App.xcodeproj/xcshareddata/xcschemes/App.xcscheme", "App/Counter.swift",
                    "Tests/CounterTests.swift", "Config/App.xcconfig", ".game/state.json", "AGENTS.md", ".gitignore"] {
            XCTAssertTrue(Files.exists(Files.join(root, rel)), rel)
        }
        var leftovers: [String] = []
        for rel in FileManager.default.enumerator(atPath: root)!.compactMap({ $0 as? String }) where !rel.hasPrefix(".git/") {
            let f = Files.join(root, rel)
            if !Files.isDir(f), let t = Files.read(f), t.contains("{{") { leftovers.append(rel) }
        }
        XCTAssertEqual(leftovers, [])
        XCTAssertTrue(try XCTUnwrap(Files.read(Files.join(root, "Config/App.xcconfig"))).contains("PRODUCT_NAME = PocketPomodoro2"))
        XCTAssertTrue(try XCTUnwrap(Files.read(Files.join(root, "Tests/CounterTests.swift"))).contains("@testable import PocketPomodoro2"))
        XCTAssertTrue(try XCTUnwrap(Files.read(Files.join(root, ".gitignore"))).contains("DerivedData/"))
        XCTAssertEqual(Sh.run(["git", "-C", root, "status", "--porcelain"]).out, "")
        XCTAssertEqual(Workflow.checkTargets(try XCTUnwrap(DB.project(p["slug"].s))).map { "\($0.0):\($0.1)" }, ["macos:test", "ios-sim:test"])
    }

    func testBadPlatformFailsCleanly() throws {
        XCTAssertThrowsError(try Projects.new("Bad", platforms: ["macos"], parent: tmp))
        XCTAssertNil(try DB.project("bad"))
    }
}
