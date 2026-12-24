// Simulator readiness and booting stay hermetic through Simulator.runner.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class SimulatorTests: Base {
    var savedRunner: Simulator.Runner!
    var calls: [[String]] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedRunner = Simulator.runner
    }

    override func tearDownWithError() throws {
        Simulator.runner = savedRunner
        try super.tearDownWithError()
    }

    func testReadinessParsesOnlyAvailableIOSDevices() {
        let payload: JSON = ["devices": [
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [["name": "iPhone 16", "udid": "A0B1C2D3-E4F5-6789-ABCD-0123456789AB", "state": "Shutdown", "isAvailable": true],
                                                               ["name": "Unavailable", "udid": "B0B1C2D3-E4F5-6789-ABCD-0123456789AB", "state": "Unavailable", "isAvailable": false]],
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [["name": "Apple TV", "udid": "C0B1C2D3-E4F5-6789-ABCD-0123456789AB", "state": "Shutdown", "isAvailable": true]]
        ]]
        Simulator.runner = { [unowned self] args, _ in
            calls.append(args)
            return ShResult(code: 0, out: payload.dump(), err: "")
        }

        let result = Simulator.readiness()
        XCTAssertEqual(result["state"].s, "ready")
        XCTAssertEqual(result["devices"].arr.map { $0["name"].s }, ["iPhone 16"])
        XCTAssertEqual(result["devices"][0]["runtime"].s, "iOS-27-2")
        XCTAssertEqual(calls, [["xcrun", "simctl", "list", "devices", "available", "-j"]])
    }

    func testNoRuntimeIsUnavailableNotServiceBlocked() {
        Simulator.runner = { [unowned self] args, _ in
            calls.append(args)
            return ShResult(code: 0, out: #"{"devices":{}}"#, err: "")
        }

        let result = Simulator.readiness()
        XCTAssertEqual(result["state"].s, "unavailable")
        XCTAssertEqual(result["reason"].s, "no-ios-runtime")
        XCTAssertTrue(result["detail"].s.contains("Xcode > Settings > Components"))
        XCTAssertTrue(result["detail"].s.contains("xcodebuild -downloadPlatform iOS"))
    }

    /// Read as text, iOS 9 comes after iOS 27 and iOS 26 before it: an app was tested on the oldest system that is installed.
    func testNewestRuntimeComesFirst() {
        func device(_ name: String, _ n: Int) -> JSON { ["name": J(name), "udid": J("A0B1C2D3-E4F5-6789-ABCD-0123456789A\(n)"), "isAvailable": true] }
        let payload: JSON = ["devices": ["com.apple.CoreSimulator.SimRuntime.iOS-9-3": [device("iPhone 6", 1)],
                                         "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [device("iPhone 16", 2)],
                                         "com.apple.CoreSimulator.SimRuntime.iOS-27-10": [device("iPhone 18", 3), device("iPhone 17", 4)],
                                         "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [device("iPhone 15", 5)]]]
        Simulator.runner = { _, _ in ShResult(code: 0, out: payload.dump(), err: "") }
        XCTAssertEqual(Simulator.readiness()["devices"].arr.map { $0["name"].s }, ["iPhone 17", "iPhone 18", "iPhone 15", "iPhone 16", "iPhone 6"])
    }

    func testAnIPadAppIsTestedOnAnIPad() throws {
        let payload = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"name":"iPad Air","udid":"D0B1C2D3-E4F5-6789-ABCD-0123456789AB","isAvailable":true},{"name":"iPhone 16","udid":"A0B1C2D3-E4F5-6789-ABCD-0123456789AB","isAvailable":true}]}}"#
        Simulator.runner = { args, _ in ShResult(code: 0, out: args[2] == "list" ? payload : "", err: "") }
        func device(_ platforms: [String], _ named: String = "") -> String {
            Apple.readySimulator(Simulator.wanted(["platforms": J(platforms)], named)).device?["name"].s ?? "none"
        }
        XCTAssertEqual(device(["ipados"]), "iPad Air")
        XCTAssertEqual(device(["ipados", "macos-appstore"]), "iPad Air")
        XCTAssertEqual(device(["ios", "ipados"]), "iPhone 16")
        XCTAssertEqual(device(["ipados"], "iphone 16"), "iPhone 16")                  // the caller asked for that one
        try Config.set("apple.simulator", "iPhone 16")
        XCTAssertEqual(device(["ipados"]), "iPhone 16")                              // the owner's choice for all apps
    }

    func testCoreSimulatorServiceFailureIsBlocked() {
        Simulator.runner = { _, _ in
            ShResult(code: 1, out: "", err: "CoreSimulatorService connection became invalid; simdiskimaged is unavailable")
        }

        let result = Simulator.readiness()
        XCTAssertEqual(result["state"].s, "blocked")
        XCTAssertEqual(result["reason"].s, "core-simulator-unavailable")
        XCTAssertTrue(result["detail"].s.contains("CoreSimulator service"))
    }

    func testBootWaitsForBootstatusAndHandlesAlreadyBooted() {
        let udid = "A0B1C2D3-E4F5-6789-ABCD-0123456789AB"
        Simulator.runner = { [unowned self] args, _ in
            calls.append(args)
            if args[2] == "boot" { return ShResult(code: 149, out: "Unable to boot device in current state: Booted", err: "") }
            return ShResult(code: 0, out: "Booted", err: "")
        }

        let result = Simulator.boot(udid)
        XCTAssertEqual(result["state"].s, "ready")
        XCTAssertEqual(calls, [["xcrun", "simctl", "boot", udid], ["xcrun", "simctl", "bootstatus", udid, "-b"]])
    }

    func testReadySimulatorHonorsConfiguredDeviceAndMarksItBooted() throws {
        let payload = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"name":"iPad Air","udid":"D0B1C2D3-E4F5-6789-ABCD-0123456789AB","isAvailable":true},{"name":"iPhone 16","udid":"A0B1C2D3-E4F5-6789-ABCD-0123456789AB","isAvailable":true}]}}"#
        Simulator.runner = { [unowned self] args, _ in
            calls.append(args)
            return ShResult(code: 0, out: args[2] == "list" ? payload : "", err: "")
        }
        XCTAssertEqual(Apple.readySimulator().device?["name"].s, "iPhone 16")          // auto prefers an iPhone
        try Config.set("apple.simulator", "ipad air")
        let (d, st) = Apple.readySimulator()
        XCTAssertEqual(d?["name"].s, "iPad Air")
        XCTAssertTrue(d?["booted"].truthy ?? false)
        XCTAssertEqual(st["state"].s, "ready")
        XCTAssertEqual(Apple.readySimulator("Pixel").status["reason"].s, "no-device")
    }

    func testIOSChecksUseTheSimulatorUnlessTurnedOff() throws {
        let p: JSON = ["platforms": ["ios"]]
        XCTAssertEqual(Workflow.checkTargets(p).map { "\($0.0):\($0.1)" }, ["macos:test", "ios-sim:test"])
        try Config.set("apple.simulator", "off")
        XCTAssertEqual(Workflow.checkTargets(p).map { "\($0.0):\($0.1)" }, ["macos:test", "ios-build:build"])
    }

    func testAllowlistAndInvalidDevicePreventRawCommands() {
        let udid = "A0B1C2D3-E4F5-6789-ABCD-0123456789AB"
        XCTAssertTrue(Simulator.isAllowed(["xcrun", "simctl", "list", "devices", "available", "-j"]))
        XCTAssertTrue(Simulator.isAllowed(["xcrun", "simctl", "boot", udid]))
        XCTAssertTrue(Simulator.isAllowed(["xcrun", "simctl", "bootstatus", udid, "-b"]))
        XCTAssertFalse(Simulator.isAllowed(["xcrun", "simctl", "shutdown", "all"]))
        XCTAssertFalse(Simulator.isAllowed(["xcrun", "simctl", "boot", "bad;command"]))

        Simulator.runner = { [unowned self] args, _ in
            calls.append(args)
            return ShResult(code: 0, out: "", err: "")
        }
        let result = Simulator.boot("bad;command")
        XCTAssertEqual(result["state"].s, "blocked")
        XCTAssertEqual(result["reason"].s, "invalid-device")
        XCTAssertTrue(calls.isEmpty)
    }
}
