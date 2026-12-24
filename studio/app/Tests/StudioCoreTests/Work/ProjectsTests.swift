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
        // a typing error in the kind was accepted, and ran as some other kind of work
        XCTAssertThrowsError(try Projects.enqueue("q", "faeture", "y")) { XCTAssertEqual("\($0)", "kind must be product, feature, fix, qa or release, not faeture") }
    }

    /// A step that was cut off, by cancelling its app or by a crash, stayed marked as running: the app could never be deleted.
    func testAnAppWithAStepThatWasCutOffCanBeDeleted() throws {
        for (slug, cancelled) in [("one", true), ("two", false)] {
            _ = try Projects.new(slug, parent: tmp, scaffold: false)
            let w = try Projects.enqueue(slug, "feature", "x")
            let step = try DB.x("INSERT INTO steps(work_id,project,node,state,started,key) VALUES(?,?,'build','running',?,'build:0')", w, slug, now()).lastRowId
            try DB.workSet(w, ["state": "running"])
            if cancelled {
                XCTAssertEqual(CLI.main(["cancel", "--project", slug]).out, "OK: project \(slug) cancelled\n")
                XCTAssertEqual(try DB.one("SELECT state FROM steps WHERE id=?", step)!["state"].s, "cancelled")
            }
            let s = Scheduler(maxParallel: 1) { _ in }
            try s.lock(); defer { s.unlock() }                                                  // the studio works on, for another app
            try Projects.setProjectState(slug, "paused")
            if !cancelled { XCTAssertThrowsError(try Projects.delete(slug), "an agent may still be at work"); try s.recover() }
            XCTAssertTrue(try Projects.delete(slug)["ok"].truthy, slug)
        }
        XCTAssertEqual(CLI.main(["resume", "--project", "nope"]).out, "FAIL: unknown project nope\n")
        XCTAssertThrowsError(try Projects.setProjectState("nope", "paused")) { XCTAssertEqual("\($0)", "unknown app nope") }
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
        XCTAssertEqual(CLI.main(["status"]).out, "OK: 0 projects\n")                            // "the app disappears from the studio"
        XCTAssertTrue(CLI.main(["status", "--project", "retired-app"]).out.contains("retired-app [deleted]"))
        XCTAssertThrowsError(try Projects.enqueue("retired-app", "fix", "would never run"))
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
        XCTAssertThrowsError(try Projects.new("Bad", platforms: ["xbox"], parent: tmp))
        XCTAssertThrowsError(try Projects.new("Bad", kind: "ap", parent: tmp)) { XCTAssertEqual("\($0)", "kind must be app, game or tool, not ap") }
        XCTAssertNil(try DB.project("bad"))
        XCTAssertFalse(Files.exists(Files.join(tmp, "bad")))
    }

    /// The window and the Studio agent say "macos"; the scaffold knew only macos-appstore and macos-direct, so neither could make a Mac app.
    func testAMacAppCanBeCreatedByTheNameOfItsSystem() throws {
        XCTAssertEqual(try Projects.new("Clock", platforms: ["macos"], parent: tmp)["platforms"].strings, ["macos-appstore"])
        XCTAssertEqual(try Projects.new("Ruler", kind: "tool", platforms: ["macos"], parent: tmp)["platforms"].strings, ["macos-direct"])
        let r = CLI.main(["new", "Tide", "--platforms", "iOS, iPadOS,macOS,ios", "--parent", tmp])
        XCTAssertEqual(r.code, 0, r.out)
        XCTAssertEqual(try DB.project("tide")?["platforms"].strings, ["ios", "ipados", "macos-appstore"])
        let m = OwnerMCP(), out = m.call("create_app", ["name": "Agenda", "platforms": "macos", "kind": "tool"])
        XCTAssertFalse(out.contains("unknown platforms"), out)
    }

    func testAnAppThatIsNoGameGetsNoGameDocuments() throws {
        let app = try Projects.new("Tide", parent: tmp)["workdir"].s
        XCTAssertFalse(Files.exists(Files.join(app, "docs/gdd.md")))
        XCTAssertEqual(JSON.parse(Files.read(Files.join(app, ".game/state.json")))?["tasks"].arr.count, 0)
        let game = try Projects.new("Star Trip", kind: "game", parent: tmp)["workdir"].s
        XCTAssertTrue(Files.exists(Files.join(game, "docs/gdd.md")))
    }

    /// "Café Übung" became caf-bung, and a name without Latin letters was refused. Folder, branch and identifier need plain letters; the app's
    /// own name stays as it is.
    func testANameInAnyScriptMakesAReadableFolder() throws {
        XCTAssertEqual(["Café Übung", "Straße", "Smørrebrød", "Погода", "Tiny  Timer 2", "Bob's “Tea”", "!!!"].map(Projects.slugify),
                       ["cafe-ubung", "strasse", "smorrebrod", "pogoda", "tiny-timer-2", "bob-s-tea", ""])
        let p = try Projects.new("Café Übung", parent: tmp), config = try XCTUnwrap(Files.read(Files.join(p["workdir"].s, "Config/App.xcconfig")))
        XCTAssertEqual([p["name"].s, p["slug"].s, p["bundle_id"].s], ["Café Übung", "cafe-ubung", "com.example.cafeubung"])
        XCTAssertTrue(config.contains("PRODUCT_NAME = CafeUbung\n") && config.contains("CFBundleDisplayName = Café Übung\n"), config)
        XCTAssertEqual(JSON.parse(Files.read(Files.join(p["workdir"].s, ".game/state.json")))?["slug"].s, "cafe-ubung")
    }
}

/// The identifier that Apple knows an app by. It cannot change after the first upload, so the owner hears of a placeholder when it is made.
final class IdentifierTests: Base {
    private func git(_ dir: String, _ args: String...) -> String { Sh.run(["git", "-C", dir] + args).out.trimmed }

    func testNewAppsTakeTheOwnersPrefix() throws {
        XCTAssertNil(Projects.bundlePrefix)
        XCTAssertEqual(try Projects.new("Tide", parent: tmp, scaffold: false)["bundle_id"].s, "com.example.tide")
        // as `gs config bundle_prefix com.me` writes it; `studio new` ignored it
        let settings = Files.join(Config.gsHome(), "config.json")
        try Files.write(settings, #"{"bundle_prefix": "com.me", "other": 1}"#)
        let p = try Projects.new("Moon Phase", parent: tmp)
        XCTAssertEqual(p["bundle_id"].s, "com.me.moonphase")
        XCTAssertTrue(try XCTUnwrap(Files.read(Files.join(p["workdir"].s, "Config/App.xcconfig"))).contains("PRODUCT_BUNDLE_IDENTIFIER = com.me.moonphase\n"))
        XCTAssertEqual(try Projects.new("Own", bundleId: "org.other.own", parent: tmp, scaffold: false)["bundle_id"].s, "org.other.own")

        try Projects.setBundlePrefix("org.me")
        XCTAssertEqual(JSON.parse(Files.read(settings)), ["bundle_prefix": "org.me", "other": 1])
        XCTAssertEqual(try Projects.new("Sun", parent: tmp, scaffold: false)["bundle_id"].s, "org.me.sun")
        for bad in ["", "me", "com.my company", "com..me", "com.exämple"] { XCTAssertThrowsError(try Projects.setBundlePrefix(bad), bad) }
        XCTAssertThrowsError(try Projects.new("Bad", bundleId: "com.my company.app", parent: tmp)) {
            XCTAssertTrue("\($0)".contains("letters, digits, hyphens and periods"), "\($0)")
        }
        XCTAssertFalse(Files.exists(Files.join(tmp, "bad")))
        try Files.write(settings, "{broken")
        XCTAssertThrowsError(try Projects.setBundlePrefix("com.me"))
        XCTAssertEqual(Files.read(settings), "{broken")                                 // never written over
    }

    func testTheOwnerHearsOfAPlaceholderWhenTheAppIsMade() throws {
        let r = CLI.main(["new", "Tide", "--parent", tmp, "--no-scaffold"]).out
        XCTAssertTrue(r.hasPrefix("OK: created tide at "), r)
        XCTAssertTrue(r.contains("com.example.tide is a placeholder"), r)
        XCTAssertTrue(r.contains("studio bundle tide com.yourname.tide"), r)
        XCTAssertTrue(CLI.main(["bundle", "--prefix", "com.me"]).out.hasPrefix("OK: new apps are called com.me."))
        let next = CLI.main(["new", "Moon", "--parent", tmp, "--no-scaffold"]).out
        XCTAssertTrue(next.contains("identifier: com.me.moon\n"), next)
        XCTAssertFalse(next.contains("placeholder"), next)
        let all = CLI.main(["bundle"]).out
        XCTAssertTrue(all.contains("tide: com.example.tide (placeholder)") && all.contains("moon: com.me.moon\n"), all)
    }

    func testChangingTheIdentifierChangesItEverywhereInOneCommit() throws {
        let p = try Projects.new("Tide", parent: tmp), root = p["workdir"].s
        try Files.write(Files.join(root, "App/Refresh.swift"), "let task = \"com.example.tide.refresh\", other = \"com.example.tidepool\"\n")
        try Files.write(Files.join(root, "notes.txt"), "com.example.tide\n")
        checkedGit(root, "add", "-A"); checkedGit(root, "commit", "-qm", "more")
        try Files.write(Files.join(root, "wip.txt"), "the owner's own edit\n")

        let r = CLI.main(["bundle", "tide", "com.me.tide"])
        XCTAssertEqual(r.code, 0, r.out)
        XCTAssertEqual(try DB.project("tide")?["bundle_id"].s, "com.me.tide")
        XCTAssertTrue(Files.read(Files.join(root, "Config/App.xcconfig"))!.contains("PRODUCT_BUNDLE_IDENTIFIER = com.me.tide\n"))
        XCTAssertTrue(Files.read(Files.join(root, "Config/Tests.xcconfig"))!.contains("PRODUCT_BUNDLE_IDENTIFIER = com.me.tide.tests\n"))
        XCTAssertEqual(Files.read(Files.join(root, "App/Refresh.swift")), "let task = \"com.me.tide.refresh\", other = \"com.example.tidepool\"\n")
        XCTAssertEqual(JSON.parse(Files.read(Files.join(root, ".game/state.json")))?["bundle_id"].s, "com.me.tide")
        XCTAssertEqual(git(root, "status", "--porcelain"), "?? wip.txt")                 // committed, and the owner's file left alone
        XCTAssertEqual(git(root, "log", "-1", "--format=%s"), "chore: app identifier com.me.tide")

        XCTAssertTrue(CLI.main(["bundle", "tide", "tide"]).out.hasPrefix("FAIL"))
        try Files.write(Files.join(root, "Config/App.xcconfig"), Files.read(Files.join(root, "Config/App.xcconfig"))! + "// mine\n")
        XCTAssertThrowsError(try Projects.setBundle("tide", "com.me.tide2")) { XCTAssertTrue("\($0)".contains("Config/App.xcconfig"), "\($0)") }
        XCTAssertEqual(try DB.project("tide")?["bundle_id"].s, "com.me.tide")
        checkedGit(root, "checkout", "--", "Config/App.xcconfig")
        XCTAssertTrue(try DB.leaseAcquire("repo:tide", "work:1"))
        XCTAssertThrowsError(try Projects.setBundle("tide", "com.me.tide2")) { XCTAssertTrue("\($0)".contains("work is running on tide"), "\($0)") }
    }

    /// An adopted app has no identifier in the studio, and one can be stored that the project does not have. Both changed no file and said OK.
    func testTheProjectSaysWhichIdentifierIsChanged() throws {
        let repo = try gitRepo()
        try Files.write(Files.join(repo, "Tide.xcodeproj/project.pbxproj"), "PRODUCT_BUNDLE_IDENTIFIER = org.old.tide;\n\"PRODUCT_BUNDLE_IDENTIFIER[sdk=macosx*]\" = \"org.old.tide.tests\";\n")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "project")
        let root = try Projects.adopt(repo, "Tide")["workdir"].s, file = Files.join(root, "Tide.xcodeproj/project.pbxproj")
        XCTAssertEqual(try Projects.setBundle("tide", "com.me.tide"), ["Tide.xcodeproj/project.pbxproj"])
        XCTAssertEqual(Files.read(file), "PRODUCT_BUNDLE_IDENTIFIER = com.me.tide;\n\"PRODUCT_BUNDLE_IDENTIFIER[sdk=macosx*]\" = \"com.me.tide.tests\";\n")
        try DB.x("UPDATE projects SET bundle_id='com.me.other' WHERE slug='tide'")
        XCTAssertEqual(try Projects.setBundle("tide", "com.me.tide"), [])                // the project has it already
        XCTAssertEqual(try DB.project("tide")?["bundle_id"].s, "com.me.tide")

        try Files.write(file, "PRODUCT_BUNDLE_IDENTIFIER = org.one;\nPRODUCT_BUNDLE_IDENTIFIER = org.two;\n")
        checkedGit(root, "commit", "-qam", "two apps")
        XCTAssertThrowsError(try Projects.setBundle("tide", "com.me.new")) { XCTAssertTrue("\($0)".contains("org.one, org.two"), "\($0)") }
        XCTAssertEqual(try DB.project("tide")?["bundle_id"].s, "com.me.tide")
    }
}
