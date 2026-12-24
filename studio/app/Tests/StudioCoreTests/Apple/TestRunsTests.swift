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
        XCTAssertEqual(TestRuns.only(" TimerTests, ListTests/testAdd,App Tests/EditTests ", root, "App.xcodeproj"),
                       ["-only-testing:App Tests/TimerTests", "-only-testing:App Tests/ListTests/testAdd", "-only-testing:App Tests/EditTests"])
        XCTAssertEqual(TestRuns.only("", root, "App.xcodeproj"), [])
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
