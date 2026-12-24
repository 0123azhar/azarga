// The setup checklist and `studio doctor`: what is missing, which apps it holds up, and the command that gets it.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class SetupTests: Base {
    /// What `simctl` really answers on a Mac that once had a runtime: its key is still there, with no devices.
    static let noRuntime = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[]}}"#

    override func setUpWithError() throws {
        try super.setUpWithError()
        let runner = Simulator.runner
        addTeardownBlock { Setup.find = Setup.locate; Setup.ghSignedIn = { false }; Simulator.runner = runner; Setup.invalidate() }
        Setup.find = { "/bin/\($0)" }
        Setup.ghSignedIn = { true }
        Setup.simulator = Simulator.readiness
        Setup.invalidate()
        Simulator.runner = { _, _ in ShResult(code: 0, out: Self.noRuntime, err: "") }
    }

    private func item(_ id: String) -> JSON { Setup.check(wait: true)["items"].arr.first { $0["id"].s == id } ?? [:] }
    private func platforms(_ slug: String, _ list: [String]) throws { try DB.x("UPDATE projects SET platforms=? WHERE slug=?", J(list).dump(), slug) }

    func testAMissingSimulatorRuntimeIsNamedWithTheCommandThatInstallsIt() throws {
        let before = item("ios-simulator")
        XCTAssertFalse(before["ok"].truthy)
        XCTAssertEqual(before["fix"].s, "xcodebuild -downloadPlatform iOS")
        XCTAssertTrue(before["note"].s.contains("9 GB"), before["note"].s)
        XCTAssertEqual(before["need"].s, "recommended")                             // no app yet: the first one is an iPhone app unless the owner says otherwise

        try project("mac-only"); try platforms("mac-only", ["macos-appstore"])
        XCTAssertEqual(item("ios-simulator")["need"].s, "optional")                 // a Mac that only builds Mac apps lacks nothing
        try project("tide"); try platforms("tide", ["ios"])
        XCTAssertEqual([item("ios-simulator")["need"].s] + item("ios-simulator")["apps"].strings, ["recommended", "tide"])
        try Projects.setProjectState("tide", "paused")
        XCTAssertEqual(item("ios-simulator")["need"].s, "optional")
        try Projects.setProjectState("tide", "active")
        try Config.set("apple.simulator", "off")                                    // the owner chose compile checks only
        XCTAssertEqual(item("ios-simulator")["need"].s, "optional")
    }

    func testAStuckSimulatorServiceIsNotAnsweredWithADownload() {
        Simulator.runner = { _, _ in ShResult(code: 1, out: "", err: "CoreSimulatorService connection became invalid") }
        let row = item("ios-simulator")
        XCTAssertEqual([row["ok"].truthy ? "ok" : "missing", row["fix"].s], ["missing", ""])
        XCTAssertTrue(row["note"].s.contains("Quit and reopen Xcode or Simulator"), row["note"].s)
    }

    func testAnXcodeThatIsNotSelectedSaysSo() {
        Setup.find = { $0 == "xcode" ? "" : "/Applications/Xcode.app" }
        let row = item("xcode")
        XCTAssertFalse(row["ok"].truthy)                                            // xcodebuild and simctl do not work then
        XCTAssertEqual(row["fix"].s, "sudo xcode-select -s /Applications/Xcode.app")
        XCTAssertTrue(item("ios-simulator")["note"].s.contains("Xcode first"))
        Setup.find = { $0.hasPrefix("xcode") ? "" : "/bin/\($0)" }
        XCTAssertEqual([item("xcode")["fix"].s, item("xcode")["found"].s], ["", ""])
    }

    /// The window asks every five seconds and must not wait for `simctl`, which can take a minute: the row appears once the answer is there.
    func testTheWindowNeverWaitsForTheSimulator() throws {
        let asked = expectation(description: "asked in the background"), gate = DispatchSemaphore(value: 0), calls = Locked(0)
        Setup.simulator = {
            calls.withValue { $0 += 1 }
            asked.fulfill()
            gate.wait()
            return ["state": "ready", "devices": [["name": "iPhone 17", "runtime": "iOS-27-3"]]]
        }
        XCTAssertFalse(Setup.report()["items"].arr.contains { $0["id"].s == "ios-simulator" })
        wait(for: [asked], timeout: 10)
        gate.signal()
        let until = Date() + 10
        var row: JSON = [:]
        while row.obj.isEmpty, Date() < until { usleep(20_000); row = Setup.report()["items"].arr.first { $0["id"].s == "ios-simulator" } ?? [:] }
        XCTAssertTrue(row["ok"].truthy)
        XCTAssertTrue(row["found"].s.contains("iOS 27.3"), row["found"].s)
        _ = Setup.report()
        XCTAssertEqual(calls.v, 1)
    }

    func testDoctorSaysWhatAnIPhoneAppStillNeeds() throws {
        func doctor() -> (ok: Bool, head: String, text: String) { let r = CLI.main(["doctor"]); return (r.code == 0, r.out.lines[0], r.out) }
        try project("mac-only"); try platforms("mac-only", ["macos-direct"])
        var r = doctor()
        XCTAssertTrue(r.ok, r.text)                                                 // not a broken Mac
        XCTAssertEqual(r.head, "OK: doctor (no provider calls)")
        XCTAssertTrue(r.text.contains("setup optional iOS Simulator: MISSING → xcodebuild -downloadPlatform iOS"), r.text)

        try project("tide"); try platforms("tide", ["ios"])
        r = doctor()
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.head, "FAIL: doctor (no provider calls): iOS Simulator is missing, needed by tide → xcodebuild -downloadPlatform iOS")

        Simulator.runner = { _, _ in
            ShResult(code: 0, out: #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-3":[{"name":"iPhone 17","udid":"A0B1C2D3-E4F5-6789-ABCD-0123456789AB","isAvailable":true}]}}"#, err: "")
        }
        XCTAssertEqual(doctor().head, "OK: doctor (no provider calls)")
    }

    func testDoctorOnANewMacIsReadyButNamesTheSimulator() {
        let r = CLI.main(["doctor"])
        XCTAssertEqual(r.code, 0, r.out)
        XCTAssertEqual(r.out.lines[0], "OK: doctor (no provider calls): ready, except for iOS Simulator → xcodebuild -downloadPlatform iOS")
    }

    func testOneAgentCLIIsEnough() throws {
        try project("mac-only"); try platforms("mac-only", ["macos-direct"])
        Setup.find = { $0 == "codex" ? "" : "/bin/\($0)" }
        XCTAssertTrue(CLI.main(["doctor"]).out.hasPrefix("OK"))
        Setup.find = { ["codex", "claude"].contains($0) ? "" : "/bin/\($0)" }
        let r = CLI.main(["doctor"]).out
        XCTAssertTrue(r.hasPrefix("FAIL: doctor (no provider calls): An agent CLI: Claude Code or Codex is missing"), r)
    }

    func testDoctorListsAppsThatStillHaveThePlaceholderIdentifier() throws {
        try project("tide"); try platforms("tide", ["macos-appstore"])
        XCTAssertTrue(CLI.main(["doctor"]).out.contains("app identifier: tide still has the placeholder com.example.… → studio bundle"))
        try DB.x("UPDATE projects SET bundle_id='com.me.tide'")
        XCTAssertFalse(CLI.main(["doctor"]).out.contains("placeholder"))
    }
}
