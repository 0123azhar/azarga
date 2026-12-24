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

    // The tested app had ended, and macOS had given its number to another program: ui_quit quit that one, and taps went to it.
    func testAnotherProgramWithTheSameNumberIsNotTheTestedApp() throws {
        _ = try Projects.new("Demo", parent: tmp, scaffold: false)
        var session: JSON = ["platform": "macos", "own": true]
        StoredProcess.remember(getpid(), in: &session)
        try Files.write(UIDrive.sessionPath("demo"), session.dump())
        XCTAssertEqual(UIDrive.pid("demo"), getpid())
        session["pid_started"] = .int(session["pid_started"].int - 1_000_000)
        try Files.write(UIDrive.sessionPath("demo"), session.dump())
        XCTAssertFalse(UIDrive.alive("demo"))
        XCTAssertEqual(UIDrive.quit("demo"), .quit)                                      // it is gone, and this process still runs
        XCTAssertFalse(Files.exists(UIDrive.sessionPath("demo")))
    }
}

/// The owner was away and the screen locked. macOS then hides every window, and the reviewer was told that every point is "outside the
/// simulated screen": it called a finished screen unfinished, because it had never seen it.
final class LockedScreenTests: Base {
    private func session(_ platform: String) throws {
        _ = try Projects.new("Demo", parent: tmp, scaffold: false)
        addTeardownBlock { [was = UIDrive.locked] in UIDrive.locked = was }
        UIDrive.locked = { true }
        var s: JSON = ["platform": J(platform), "udid": "U", "window": platform == "ios-sim" ? "iPhone 17 – iOS 27.3" : ""]
        StoredProcess.remember(getpid(), in: &s)
        try Files.write(UIDrive.sessionPath("demo"), s.dump())
    }

    func testASimulatorIsStillSeenAndTheReasonIsSaid() throws {
        try session("ios-sim")
        let (ok, text) = UIDrive.view("demo")
        XCTAssertTrue(ok, "its picture does not need a window")
        XCTAssertTrue(text.contains("screen is locked") && text.contains("appearance"), text)
    }

    func testAMacAppCannotBeSeen() throws {
        try session("macos")
        let (ok, text) = UIDrive.view("demo")
        XCTAssertFalse(ok)
        XCTAssertTrue(text.contains("screen is locked"), text)
    }

    func testNothingIsTappedOrTypedIntoTheLoginWindow() throws {
        try session("ios-sim")
        for (tool, act) in [("ui_tap", { _ = try UIDrive.tap("demo", id: nil, label: "", x: 10, y: 10) }), ("ui_type", { _ = try UIDrive.type("demo", "x", id: nil, label: "") }),
                            ("ui_key", { _ = try UIDrive.key("demo", "return") }), ("ui_scroll", { _ = try UIDrive.scroll("demo", dy: 300, id: nil, label: "") }),
                            ("computer", { try DesktopDrive.ready() })] as [(String, () throws -> Void)] {
            XCTAssertThrowsError(try act(), tool) { XCTAssertTrue("\($0)".contains("screen is locked"), "\(tool): \($0)") }
        }
    }
}

/// macOS did not let the tested app come to the front, and Return went to the editor that the owner had open.
final class FrontAppTests: Base {
    private var sent: [(event: CGEvent, pid: pid_t?)] = []

    private func session(_ platform: String, inFront: Bool) throws {
        if try DB.project("demo") == nil { _ = try Projects.new("Demo", parent: tmp, scaffold: false) }
        addTeardownBlock { [was = (UIDrive.emit, UIDrive.inFront, UIDrive.frontPause)] in (UIDrive.emit, UIDrive.inFront, UIDrive.frontPause) = was }
        UIDrive.frontPause = 0
        UIDrive.emit = { [unowned self] in sent.append(($0, $1)) }                       // nothing leaves this test, whatever it does
        UIDrive.inFront = { XCTAssertEqual($0, getpid()); return inFront }
        var s: JSON = ["platform": J(platform)]
        StoredProcess.remember(getpid(), in: &s)
        try Files.write(UIDrive.sessionPath("demo"), s.dump())
    }

    func testNothingIsSentWhileAnotherAppIsInFront() throws {
        for platform in ["macos", "ios-sim"] {
            try session(platform, inFront: false)
            for act in [{ try UIDrive.press("demo", try UIDrive.chord("return")) }, { try UIDrive.write("demo", "Hello") }, { try UIDrive.click("demo", CGPoint(x: 5, y: 5)) },
                        { try UIDrive.wheel("demo", 300, at: CGPoint(x: 5, y: 5)) }] {
                XCTAssertThrowsError(try act()) { XCTAssertTrue("\($0)".contains("did not come to the front"), "\($0)") }
            }
        }
        XCTAssertEqual(sent.count, 0)
    }

    /// The owner can click elsewhere in the middle of a long text.
    func testKeysGoToTheMacAppItself() throws {
        try session("macos", inFront: true)
        try UIDrive.press("demo", try UIDrive.chord("cmd+s"))
        try UIDrive.write("demo", "Hi")
        XCTAssertEqual(sent.count, 6)
        XCTAssertEqual(Set(sent.map(\.pid)), [getpid()])
        sent = []
        try session("ios-sim", inFront: true)
        try UIDrive.press("demo", try UIDrive.chord("return"))
        XCTAssertEqual(sent.map(\.pid), [nil, nil], "the window of the simulator takes keys only from the keyboard")
    }
}

/// Dark mode and the largest text size, which every screen is judged in, could not be shown at all.
final class ShownAsTests: Base {
    private var set: [String: String] = [:], calls: [[String]] = [], written: [String] = [], broken = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        addTeardownBlock { [was = SimulatorDisplay.sh] in SimulatorDisplay.sh = was }
        SimulatorDisplay.sh = { [unowned self] a in
            calls.append(a)
            if Array(a.prefix(7)) == ["xcrun", "simctl", "spawn", "U", "defaults", "write", "com.apple.Accessibility"], Array(a.suffix(2)) == ["-bool", "true"] { written.append(a[7]); return (0, "") }
            XCTAssertEqual(Array(a.prefix(4)), ["xcrun", "simctl", "ui", "U"])
            if broken { return (1, "Unable to boot") }
            if a.count == 6 { set[a[4]] = a[5]; return (0, "") }
            return (0, (set[a[4]] ?? "unsupported") + "\n")
        }
    }

    private func shown(_ platform: String = "ios-sim", appearance: String = "", textSize: String = "", _ look: () throws -> Void = {}) throws {
        if try DB.project("demo") == nil { _ = try Projects.new("Demo", parent: tmp, scaffold: false) }
        try Files.write(UIDrive.sessionPath("demo"), (["platform": J(platform), "udid": "U"] as JSON).dump())
        try UIDrive.shown("demo", appearance: appearance, textSize: textSize, wait: 0, look)
    }

    func testOneLookInDarkAtTheLargestTextLeavesTheSimulatorAsItWas() throws {
        set = ["appearance": "light", "content_size": "small"]
        var during: [String: String] = [:]
        try shown(appearance: "dark", textSize: "largest") { during = self.set }
        XCTAssertEqual(during, ["appearance": "dark", "content_size": "accessibility-extra-extra-extra-large"])
        XCTAssertEqual(set, ["appearance": "light", "content_size": "small"], "the next tests would have run with another text size")
        let made = calls.count
        try SimulatorDisplay.restore("U")
        XCTAssertEqual(calls.count, made, "nothing is left to put back")
    }

    func testItsOwnSettingsComeBackWhenTheLookFails() throws {
        set = ["appearance": "light", "content_size": "large"]
        XCTAssertThrowsError(try shown(appearance: "dark") { throw StudioError.value("no picture") })
        XCTAssertEqual(set["appearance"], "light")
    }

    /// The owner's Stop ends the process in the middle of a look: the next look or test finds what it left, and does not take it for the simulator's own.
    func testALookThatWasStoppedMidwayIsPutRight() throws {
        set = ["appearance": "light", "content_size": "small"]
        XCTAssertThrowsError(try shown(textSize: "largest") { self.broken = true }) { XCTAssertTrue("\($0)".contains("did not get its content_size (small) back"), "\($0)") }
        XCTAssertEqual(set["content_size"], "accessibility-extra-extra-extra-large")
        broken = false
        try shown(appearance: "dark") { XCTAssertEqual(self.set["content_size"], "small") }
        XCTAssertEqual(set, ["appearance": "light", "content_size": "small"])
    }

    /// A screen test of an app found "0 labels" on every simulator that nobody had looked into yet.
    func testAnAppsTestsFindTheSimulatorReadable() throws {
        set = ["appearance": "light", "content_size": "small"]
        XCTAssertThrowsError(try shown(textSize: "largest") { self.broken = true })
        broken = false
        calls = []
        let hold = try SimulatorDisplay.prepare("U")
        XCTAssertFalse(SimulatorDriver.free("U", wait: 0))
        hold.release()
        XCTAssertEqual(set["content_size"], "small", "what a stopped look left")
        XCTAssertEqual(written, ["ApplicationAccessibilityEnabled", "AccessibilityEnabled"])
    }

    func testAPlainLookAsksTheSimulatorNothing() throws {
        try shown()
        XCTAssertEqual(calls, [])
    }

    func testWhatCannotBeShownIsRefused() throws {
        set = ["appearance": "light"]
        XCTAssertThrowsError(try shown(appearance: "sepia")) { XCTAssertTrue("\($0)".contains("light or dark"), "\($0)") }
        XCTAssertThrowsError(try shown(textSize: "huge")) { XCTAssertTrue("\($0)".contains("normal or largest"), "\($0)") }
        XCTAssertThrowsError(try shown(appearance: "dark", textSize: "largest"), "this simulator has no text size") { XCTAssertTrue("\($0)".contains("content_size"), "\($0)") }
        XCTAssertEqual(set, ["appearance": "light"])
        XCTAssertThrowsError(try shown("macos", appearance: "dark")) { XCTAssertTrue("\($0)".contains("iOS Simulator"), "\($0)") }
    }
}

final class KeyTests: XCTestCase {
    // A character without a key of its own got the code of "a": cmd+. (stop) selected everything, and the next typed text replaced it.
    func testACombinationNamesItsOwnKey() throws {
        func code(_ combo: String) throws -> Int { Int(try UIDrive.chord(combo).code) }
        XCTAssertEqual(try ["cmd+a", "cmd+.", "cmd+`", "cmd+,", "cmd+s", "ctrl+return"].map(code), [0, 47, 50, 43, 1, 36])
        XCTAssertEqual(try UIDrive.chord("shift+cmd+z").flags, [.maskShift, .maskCommand])
        XCTAssertEqual(try UIDrive.chord("é").text, "é")                                  // typed as text: needs no key
        for unknown in ["cmd+é", "cmd+", "volume"] {
            XCTAssertThrowsError(try UIDrive.chord(unknown), unknown) { XCTAssertTrue("\($0)".hasPrefix("unknown key"), "\($0)") }
        }
    }
}

final class BugHuntScrollReplyTests: XCTestCase {
    // ui_scroll/computer_scroll replied "scrolled <dy>" with the distance asked for, not the 40-point steps actually sent
    // (capped at ±10 000): 300 scrolled 280, 50 000 scrolled 10 000 and 0 scrolled -40.
    /// An empty field of a Mac window has only the grey text in it: `studio window … type --in Name` did not find it.
    func testAMacFieldIsNamedByItsGreyText() {
        func name(_ a: [String: String]) -> String { UIDrive.name { a[$0] ?? "" } }
        XCTAssertEqual(name(["AXPlaceholderValue": "Name", "AXHelp": "Your first name"]), "Name")
        XCTAssertEqual(name(["AXTitle": "First name", "AXPlaceholderValue": "Name"]), "First name")
        XCTAssertEqual(name(["AXHelp": "Your first name"]), "Your first name")
        XCTAssertEqual(name([:]), "")
    }

    func testScrollReplySaysTheDistanceActuallyScrolled() {
        XCTAssertEqual(UIDrive.scrolled(300), "scrolled 280")
        XCTAssertEqual(UIDrive.scrolled(-300), "scrolled -280")
        XCTAssertEqual(UIDrive.scrolled(0), "scrolled -40")
        XCTAssertEqual(UIDrive.scrolled(50_000), "scrolled 10000 (at most 10000 points per call)")
        XCTAssertEqual(UIDrive.scrolled(Int.min), "scrolled -10000 (at most 10000 points per call)")
    }

    /// A field that sends its text off at Return is empty again. That was reported as text that had not arrived, and typed once more.
    func testAFieldThatReturnEmptiesGotItsText() {
        XCTAssertTrue(UIDrive.missed("Buy milk", role: "AXTextField", before: "", after: ""))
        XCTAssertFalse(UIDrive.missed("Buy milk\n", role: "AXTextField", before: "", after: ""))
        XCTAssertFalse(UIDrive.missed("Buy milk", role: "AXTextField", before: "", after: "Buy milk"))
        XCTAssertFalse(UIDrive.missed("Buy milk", role: "AXButton", before: "", after: ""))
    }
}
