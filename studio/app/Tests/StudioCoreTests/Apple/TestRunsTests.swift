// Test runs take the time they need, and no run is made twice.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class TestRunsTests: GitEnvBase {
    private var p: JSON = .null, w = 0
    private var slug: String { p["slug"].s }
    private var root: String { p["workdir"].s }

    override func setUpWithError() throws {
        try super.setUpWithError()
        p = try Projects.new("Pocket Timer", parent: tmp, scaffold: false)
        w = try Projects.enqueue(slug, "feature", "Add a timer")
        let run = Spans.open("work", "Add a timer", work: w, project: slug)
        addTeardownBlock { Spans.close(run, ok: true) }
        let real = (Workflow.xcode, MCPServer.xcode)
        addTeardownBlock { (Workflow.xcode, MCPServer.xcode) = real }
    }
    private func passed(_ kind: String = "mac", _ result: String = "pass", code: String? = nil) throws {
        try Apple.record(slug, w, kind, "test", "macOS", result, "12 passed, 0 failed, 0 skipped", logPath: "/tmp/a.log",
                         detail: ["code": J(try code ?? Git.tree(root)), "xcode": try Apple.toolchain()["xcode"]])
    }

    func testARunOfSomeTestsNamesTheirTarget() throws {
        try Files.write(Files.join(root, "App.xcodeproj/project.pbxproj"), """
        isa = PBXNativeTarget;
        name = App;
        productType = "com.apple.product-type.application";
        };
        isa = PBXNativeTarget;
        name = "App Tests";
        productType = "com.apple.product-type.bundle.unit-test";
        };
        """)
        XCTAssertEqual(TestRuns.only(" TimerTests, ListTests/testAdd,App Tests/EditTests ", root, "App.xcodeproj", "App"),
                       ["-only-testing:App Tests/TimerTests", "-only-testing:App Tests/ListTests/testAdd()", "-only-testing:App Tests/EditTests", "-only-testing:App Tests/App Tests/EditTests"],
                       "a class can have the name of its target")
        XCTAssertEqual(TestRuns.only("", root, "App.xcodeproj", "App"), [])
        XCTAssertEqual(TestRuns.only("ListTests/Sorting,ListTests/adds(n:)", root, "App.xcodeproj", "App"),
                       ["-only-testing:App Tests/ListTests/Sorting", "-only-testing:App Tests/ListTests/adds(n:)"], "Xcode finds a function of Swift Testing only with its parentheses")
    }

    /// The agent has run all tests, and the studio commits its work: the code is the same, so the studio does not run them again.
    func testAPassOnTheSameCodeIsTakenOver() throws {
        var runs = 0
        Workflow.xcode = { _, _, _, _ in runs += 1; return ["result": "pass", "summary": "run again"] }
        try Files.write(Files.join(root, "App/Timer.swift"), "let a = 1\n")
        try passed()
        _ = try Git.commit(root, "feat: timer")
        let r = try Workflow.runTarget(slug, w, ("macos", "test"))
        XCTAssertEqual(r["result"].s, "pass"); XCTAssertEqual(r["summary"].s, "12 passed, 0 failed, 0 skipped"); XCTAssertEqual(runs, 0)
        let row = try XCTUnwrap(DB.one("SELECT * FROM evidence WHERE id=?", r["evidence_id"]))
        XCTAssertEqual(row["commit_sha"].s, Git.head(root), "it proves the commit"); XCTAssertEqual(row["log_path"].s, "/tmp/a.log")

        try Files.write(Files.join(root, "App/Timer.swift"), "let a = 2\n")
        XCTAssertEqual(try Workflow.runTarget(slug, w, ("macos", "test"))["summary"].s, "run again"); XCTAssertEqual(runs, 1)
    }

    func testWhatHasFailedSinceOrBelongsToAnEarlierRunIsRunAgain() throws {
        var runs = 0
        Workflow.xcode = { _, _, _, _ in runs += 1; return ["result": "pass"] }
        try passed()
        try passed("mac", "fail")
        _ = try Workflow.runTarget(slug, w, ("macos", "test"))
        XCTAssertEqual(runs, 1, "a test that fails now and then has to pass")
        try passed()
        Spans.close(Spans.open("work", "again", work: w, project: slug), ok: true)               // the owner has asked for the checks again
        _ = try Workflow.runTarget(slug, w, ("macos", "test"))
        XCTAssertEqual(runs, 2)
        try passed("simulator")
        _ = try Workflow.runTarget(slug, w, ("macos", "test"))
        XCTAssertEqual(runs, 3, "another platform proves nothing here")
    }

    func testAnAgentIsToldThatTheTestsHavePassedAlready() throws {
        var asked: [String] = []
        MCPServer.xcode = { _, _, plat, act, _, only in asked.append("\(plat):\(act):\(only)"); return ["result": "pass", "summary": "ran"] }
        let srv = try MCPServer(role: "engineer", project: slug, workId: w)
        try passed()
        XCTAssertTrue(srv.call("apple_test", ["platform": "macos"]).contains("exactly this code")); XCTAssertEqual(asked, [])
        XCTAssertTrue(srv.call("apple_test", ["platform": "macos", "only": "TimerTests"]).hasPrefix("OK")); XCTAssertEqual(asked, ["macos:test:TimerTests"])
    }

    /// A run of some tests says nothing about the others.
    func testSomeTestsProveNothing() throws {
        try Apple.record(slug, w, TestRuns.some, "test", "macOS", "pass", "1 passed", detail: ["code": J(Git.tree(root)), "xcode": Apple.toolchain()["xcode"]])
        XCTAssertNil(try TestRuns.known(slug, w, "macos", "test"))
        XCTAssertFalse(Proof.checkKinds.contains(TestRuns.some))
    }

    /// Each waits until the other one has begun.
    func testThePlatformsAreCheckedSideBySide() throws {
        try XCTSkipIf(ProcessInfo.processInfo.physicalMemory < TestRuns.roomy)
        let both = DispatchGroup()
        both.enter(); both.enter()
        Workflow.xcode = { _, _, plat, _ in
            both.leave()
            return ["result": both.wait(timeout: .now() + 5) == .success ? "pass" : "fail", "summary": J(plat), "target": J(plat)]
        }
        try DB.x("UPDATE projects SET platforms='[\"ios\",\"macos\"]' WHERE slug=?", slug)
        let r = try Workflow.runChecks(w, try XCTUnwrap(DB.project(slug)))
        XCTAssertTrue(r["ok"].truthy, r.dump()); XCTAssertEqual(r["results"].arr.map { $0["target"].s }, ["macos", "ios-sim"])
    }

    // -------------------------------------------------- what checks side by side can hide
    private func checksPass() throws -> Bool {
        try Proof.ledger(try XCTUnwrap(DB.work(w)), criteria: [], report: [:], candidate: Git.head(root))["checks_pass"].truthy
    }
    /// The studio checks the app in the simulator settings of `ios-build`: these are the results, and the compile ends first.
    private func round(compile: String, tests: String) throws {
        Workflow.xcode = { [slug, w] _, _, plat, act in
            if plat == "macos" { usleep(200_000) }
            let mac = plat == "macos", result = mac ? tests : compile
            try Apple.record(slug, w, mac ? "mac" : "build-only", act, mac ? "macOS" : "iOS (compile only, unsigned)", result, "")
            return ["result": J(result), "target": J(plat)]
        }
        _ = try Workflow.runChecks(w, try XCTUnwrap(DB.project(slug)))
    }

    /// The compile for iOS fails at once, and the tests on the Mac end after it.
    func testAFailedCompileIsNotHiddenByTestsThatEndLater() throws {
        try Config.set("apple.simulator", "off")
        try DB.x("UPDATE projects SET platforms='[\"ios\"]' WHERE slug=?", slug)
        try round(compile: "fail", tests: "pass")
        XCTAssertFalse(try checksPass())
        try round(compile: "pass", tests: "pass")
        XCTAssertTrue(try checksPass())
    }

    /// What an agent could not compile on its way, or a command that the owner has corrected since, is never repeated. It holds nothing up.
    func testOnlyTheLastRoundCounts() throws {
        try Apple.record(slug, w, "build-only", "build", "iOS (compile only, unsigned)", "fail", "no space left")
        func check(_ commands: [[String]]) throws -> Bool {
            let policy: JSON = ["checks": J(commands.map { ["name": J($0[0]), "cmd": J(Array($0.dropFirst()))] as JSON })]
            try DB.x("UPDATE projects SET policy=? WHERE slug=?", policy.dump(), slug)
            _ = try Workflow.runChecks(w, try XCTUnwrap(DB.project(slug)))
            return try checksPass()
        }
        XCTAssertFalse(try check([["lint", "/usr/bin/false"], ["unit", "/usr/bin/true"]]))
        XCTAssertTrue(try check([["lint", "/usr/bin/true", "--all"], ["unit", "/usr/bin/true"]]))
    }

    /// Two runs in one folder of products disturb each other. A check in the simulator becomes a compile for iOS when no simulator is ready.
    func testChecksThatShareAFolderRunOneAfterTheOther() throws {
        let running = Locked<[String: Int]>([:]), met = Locked<[String]>([])
        Workflow.xcode = { _, _, plat, act in
            let folder = plat == "macos" ? "macos" : "ios"
            running.withValue { r in r[folder, default: 0] += 1; if r[folder]! > 1 { met.withValue { $0.append("\(plat) \(act)") } } }
            usleep(100_000)
            running.withValue { $0[folder]! -= 1 }
            return ["result": "pass", "summary": "ok", "target": J("\(plat) \(act)")]
        }
        let all = [["ios-sim", "build"], ["macos", "build"], ["ios-build", "build"], ["macos", "test"], ["ios-sim", "test"]]
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", (["apple": ["checks": J(all.map { J($0) })]] as JSON).dump(), slug)
        let r = try Workflow.runChecks(w, try XCTUnwrap(DB.project(slug)))
        XCTAssertEqual(met.v, []); XCTAssertEqual(r["results"].arr.map { $0["target"].s }, all.map { $0.joined(separator: " ") }, "in the order of the list")
    }

    /// The item is paused, so its run is still open. Its owner asks for the checks again, because they do not trust what it says.
    func testChecksThatAreAskedForRunAgain() throws {
        try passed()
        XCTAssertNotNil(try TestRuns.known(slug, w, "macos", "test"))
        try DB.workSet(w, ["state": "paused"])
        XCTAssertTrue(AppState.runStep(w, "verify")["ok"].truthy)
        _ = Spans.workRoot(w, slug, "Add a timer")
        XCTAssertNil(try TestRuns.known(slug, w, "macos", "test"))
    }

    // -------------------------------------------------- some tests
    /// Run some tests with this xcodebuild. Gives the result and the arguments that it got.
    private func some(_ only: String, _ script: String) throws -> (result: JSON, args: String) {
        func target(_ name: String) -> String { "isa = PBXNativeTarget;\nname = \(name);\nproductType = \"com.apple.product-type.bundle.unit-test\";\n\t\t};\n" }
        try Files.write(Files.join(root, "App.xcodeproj/project.pbxproj"), target("AppTests") + target("OldTests"))
        try fakeXcode("echo \"$@\" > '\(tmp)/args'\n" + script)
        return (try Apple.xcode(slug, w, "macos", "test", only: only), Files.read(Files.join(tmp, "args")) ?? "")
    }

    /// xcodebuild refuses a target that the scheme does not test, and then none of the tests runs.
    func testOnlyTheTargetsOfTheSchemeAreNamed() throws {
        let scheme = Files.join(root, "App.xcodeproj/xcshareddata/xcschemes/App.xcscheme")
        try Files.write(scheme, """
            <Scheme><BuildAction><BuildableReference BlueprintName = "OldTests"></BuildableReference></BuildAction><TestAction><Testables>
            <TestableReference skipped = "NO"><BuildableReference BlueprintName = "AppTests"></BuildableReference></TestableReference>
            <TestableReference skipped = "YES"><BuildableReference BlueprintName = "OldTests"></BuildableReference></TestableReference></Testables></TestAction></Scheme>
            """)
        var args = try some("TimerTests", "exit 1").args
        XCTAssertTrue(args.contains("-only-testing:AppTests/TimerTests")); XCTAssertFalse(args.contains("OldTests"), args)
        try Files.write(scheme, "<Scheme><TestAction><TestPlans><TestPlanReference reference = \"container:Plans/All.xctestplan\" default = \"YES\"></TestPlanReference></TestPlans></TestAction></Scheme>")
        try Files.write(Files.join(root, "Plans/All.xctestplan"), "{\"testTargets\": [{\"target\": {\"name\": \"AppTests\"}}, {\"enabled\": false, \"target\": {\"name\": \"OldTests\"}}]}")
        args = try some("TimerTests", "exit 1").args
        XCTAssertTrue(args.contains("-only-testing:AppTests/TimerTests")); XCTAssertFalse(args.contains("OldTests"), args)
        try FileManager.default.removeItem(atPath: scheme)
        XCTAssertTrue(try some("TimerTests", "exit 1").args.contains("-only-testing:OldTests/TimerTests"), "without a shared scheme Xcode tests all targets")
    }

    /// An app can have a test that takes longer than most.
    func testTheOwnerSetsHowLongOneTestMayTake() throws {
        XCTAssertTrue(try some("", "exit 1").args.contains("-default-test-execution-time-allowance 120"))
        try Config.set("xcode_test_s", 300)
        XCTAssertTrue(try some("", "exit 1").args.contains("-default-test-execution-time-allowance 300"))
        try Config.set("xcode_test_s", 0)
        XCTAssertFalse(try some("", "exit 1").args.contains("-test-timeouts-enabled"))
    }

    /// The tests were taken over, so nothing was built for them. What lies there can be from a state that the agent only tried.
    func testTheMacAppIsBuiltBeforeItIsLaunched() throws {
        let app = Files.join(Config.artifacts(slug), "DerivedData-macos/Build/Products/Debug/App.app/Contents/MacOS/App")
        try Files.write(app, "#!/bin/sh\nsleep 60\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app)
        try Files.write(Files.join(root, "App.xcodeproj/project.pbxproj"), "")
        try fakeXcode("echo 'a.swift:1:1: error: no'; exit 65")
        let r = try DeviceRun.mac(try XCTUnwrap(DB.project(slug)), w)
        XCTAssertEqual(r["result"].s, "fail"); XCTAssertTrue(r["summary"].s.contains("macOS build"), r["summary"].s)
    }

    func testWhyNoTestRan() throws {
        let none = "echo 'Executed 0 tests, with 0 failures'"
        XCTAssertEqual(try some("TimrTests", none).result["summary"].s, "no test is called TimrTests")
        let locked = try some("TimerTests", none + "; echo 'error: The device is locked'; exit 65").result
        XCTAssertEqual(locked["result"].s, "blocked"); XCTAssertFalse(locked["summary"].s.contains("no test is called"), locked["summary"].s)
        try Config.set("xcode_stall_s", 1)
        let hung = try some("TimerTests", none + "; sleep 30").result["summary"].s
        XCTAssertTrue(hung.hasPrefix("hung:"), hung)
    }

    func testWhereTheTimeWent() throws {
        let t = now() - 3600
        func span(_ kind: String, _ name: String, _ from: Double, _ min: Double, _ parent: Int? = nil) throws -> Int {
            try DB.x("INSERT INTO spans(parent,work_id,project,kind,name,started,ended,dur_s,ok) VALUES(?,?,?,?,?,?,?,?,1)", parent, w, slug, kind, name, t + from * 60, t + (from + min) * 60, min * 60).lastRowId
        }
        try DB.x("DELETE FROM spans")
        _ = try span("work", "Add a timer", 0, 40)
        let build = try span("agent", "build:apple_engineering", 0, 10)
        _ = try span("step", "build", 0, 10); _ = try span("tool", "mcp__studio__apple_test", 2, 4, build); _ = try span("tool", "mcp__studio__file_read", 1, 1, build)
        _ = try span("step", "verify", 10, 2); _ = try span("step", "device", 12, 1); _ = try span("step", "debug", 40, 0)
        XCTAssertEqual(Spans.timeLine(w), "agents 6 min, tests 7 min, waiting 27 min")
        let all = try Spans.stats(days: 1, project: slug)
        XCTAssertEqual(all["item_min"].dbl, 13); XCTAssertEqual(all["tests_pct"].dbl, 54)
    }
}
