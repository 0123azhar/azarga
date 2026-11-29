// The app's device light: green only when a signed device run would work, red with the reason, grey with no device.
@testable import StudioCore
import XCTest

final class DeviceSignalTests: XCTestCase {
    let good: JSON = ["name": "Test iPhone", "paired": true, "available": true, "dev_mode": true, "state": "available (paired)"]

    func testReadyNeedsDeviceTeamAndIdentity() {
        XCTAssertEqual(Apple.deviceSignal([good], team: "ABCDE12345", devIdentity: true)["state"].s, "ready")
        let noTeam = Apple.deviceSignal([good], team: "", devIdentity: true)
        XCTAssertEqual(noTeam["state"].s, "blocked")
        XCTAssertTrue(noTeam["detail"].s.contains("no development team"))
        XCTAssertTrue(Apple.deviceSignal([good], team: "ABCDE12345", devIdentity: false)["detail"].s.contains("Apple Development"))
    }

    func testBlockedDeviceNamesEveryReason() {
        var d = good
        d["dev_mode"] = false
        d["available"] = false
        let s = Apple.deviceSignal([d], team: "ABCDE12345", devIdentity: true)
        XCTAssertEqual(s["state"].s, "blocked")
        XCTAssertTrue(s["detail"].s.contains("Developer Mode is off"))
        XCTAssertTrue(s["detail"].s.contains("not reachable"))
        XCTAssertTrue(s["detail"].s.contains("-destination"))
    }

    func testNoDeviceIsNeutralAndAReadyDeviceWins() {
        XCTAssertEqual(Apple.deviceSignal([], team: "", devIdentity: false)["state"].s, "none")
        var off = good
        off["available"] = false
        XCTAssertEqual(Apple.deviceSignal([off, good], team: "ABCDE12345", devIdentity: true)["state"].s, "ready")
    }

    func testEveryDeviceIsListedReadyFirst() {
        var pad = good
        pad["name"] = "Test iPad"
        pad["available"] = false
        let s = Apple.deviceSignal([pad, good], team: "ABCDE12345", devIdentity: true)
        XCTAssertEqual(s["state"].s, "ready")
        XCTAssertEqual(s["title"].s, "Test iPhone, Test iPad")
        XCTAssertEqual(s["devices"].arr.map { $0["name"].s }, ["Test iPhone", "Test iPad"])
        XCTAssertTrue(s["detail"].s.contains("Test iPhone is ready"))
        XCTAssertTrue(s["detail"].s.contains("Test iPad would fail signing"))
        XCTAssertTrue(s["detail"].s.contains("-destination"))
    }
}
