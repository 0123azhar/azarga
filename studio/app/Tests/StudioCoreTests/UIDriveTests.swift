// UIDrive and DesktopDrive: scroll steps and replies, typing cap, quit check.
@_spi(Internal) import SwilChainTools
import Foundation
import XCTest
@testable import StudioCore

final class BugHuntScrollTests: XCTestCase {
    func testScrollStepsAreBoundedForAnyDistance() {
        XCTAssertEqual(UIDrive.scrollSteps(300).count, 7)
        XCTAssertEqual(UIDrive.scrollSteps(300).wheel, -40)
        XCTAssertEqual(UIDrive.scrollSteps(-300).wheel, 40)
        XCTAssertEqual(UIDrive.scrollSteps(0).count, 1)
        for dy in [Int.min, Int.max, 10_000_000] {
            XCTAssertLessThanOrEqual(UIDrive.scrollSteps(dy).count, 250, "\(dy)")
        }
        XCTAssertEqual(UIDrive.scrollSteps(Int.min).wheel, 40)
    }
}

final class BugHuntTypeTests: Base {
    // ui_type/computer_type post two key events and wait 30 ms per character with no limit: a 100 000-character text typed
    // into the app (or the owner's desktop) for ~50 minutes, even after the run was killed. Refused before any key is sent.
    func testTypingRefusesTextOverTheCap() {
        let long = String(repeating: "x", count: 1_001)
        for (tool, call) in [("ui_type", { _ = try UIDrive.type("demo", long, id: nil, label: "") }),
                             ("computer_type", { _ = try DesktopDrive.type(long) })] as [(String, () throws -> Void)] {
            XCTAssertThrowsError(try call(), tool) { XCTAssertTrue("\($0)".contains("at most 1000 characters"), "\(tool): \($0)") }
        }
    }
}

final class BugHuntQuitTests: Base {
    // ui_quit asked the app to quit and reported "quit" without checking: an app that ignored the request (a modal sheet, a hang)
    // kept running while the agent believed it was gone.
    func testQuitReportsAnAppThatDidNotQuit() throws {
        _ = try Projects.new("Demo", parent: tmp, scaffold: false)
        addTeardownBlock { [grace = UIDrive.quitGrace] in UIDrive.quitGrace = grace }
        UIDrive.quitGrace = 0.3
        let app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["60"]
        try app.run()
        defer { app.terminate() }
        try Files.write(UIDrive.sessionPath("demo"), (["platform": "macos", "own": true, "pid": .int(Int(app.processIdentifier))] as JSON).dump())
        let out = try MCPServer(role: "qa", project: "demo").call("ui_quit")
        XCTAssertTrue(out.hasPrefix("FAIL") && out.contains("did not quit"), out)
        XCTAssertTrue(app.isRunning)
        XCTAssertTrue(Files.exists(UIDrive.sessionPath("demo")))                         // still reachable by ui_view and ui_quit
    }
}

final class BugHuntScrollReplyTests: XCTestCase {
    // ui_scroll/computer_scroll replied "scrolled <dy>" with the distance asked for, not the 40-point steps actually sent
    // (capped at ±10 000): 300 scrolled 280, 50 000 scrolled 10 000 and 0 scrolled -40.
    func testScrollReplySaysTheDistanceActuallyScrolled() {
        XCTAssertEqual(UIDrive.scrolled(300), "scrolled 280")
        XCTAssertEqual(UIDrive.scrolled(-300), "scrolled -280")
        XCTAssertEqual(UIDrive.scrolled(0), "scrolled -40")
        XCTAssertEqual(UIDrive.scrolled(50_000), "scrolled 10000 (at most 10000 points per call)")
        XCTAssertEqual(UIDrive.scrolled(Int.min), "scrolled -10000 (at most 10000 points per call)")
    }
}
