// The window that shows a simulator: Simulator.app, or Device Hub from Xcode 27 on, which shows the owner's own devices as well.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

/// A part of a window as the accessibility tree names it.
private struct Part: ScreenPart {
    var role = "AXGroup", subrole = "", title = "", children: [Part] = []
}

final class SimulatorWindowTests: Base {
    private func xcode(_ apps: String...) throws -> String {
        let developer = Files.join(tmp, "Xcode.app/Contents/Developer")
        try Files.mkdir(developer)
        for app in apps { try Files.mkdir(Files.join(tmp, "Xcode.app/Contents", app)) }
        return developer
    }

    /// Xcode 27 has no Simulator.app. ui_launch ended with "Simulator.app is not running", so no agent could see or use an iOS app.
    func testDeviceHubShowsTheSimulatorWhereXcodeHasNoSimulatorApp() throws {
        let hub = SimulatorWindow.app(developer: try xcode("Applications/DeviceHub.app"))
        XCTAssertTrue(hub.path.hasSuffix("Xcode.app/Contents/Applications/DeviceHub.app") && hub.isHub, hub.path)
        XCTAssertEqual(SimulatorWindow.command(hub, udid: "AB-12"), ["open", "-a", hub.path, "devices://device/open?id=AB-12"])
        let old = SimulatorWindow.app(developer: try xcode("Developer/Applications/Simulator.app", "Applications/DeviceHub.app"))
        XCTAssertTrue(old.path.hasSuffix("Contents/Developer/Applications/Simulator.app") && !old.isHub, old.path)
        XCTAssertEqual(SimulatorWindow.command(old, udid: "AB-12"), ["open", "-a", old.path, "--args", "-CurrentDeviceUDID", "AB-12"])
    }

    func testTheTitleOfTheWindowNamesTheDeviceAndItsSystem() {
        XCTAssertEqual(SimulatorWindow.title(["name": "iPhone 17", "runtime": "iOS-27-3"]), "iPhone 17 – iOS 27.3")
        XCTAssertEqual(SimulatorWindow.title(["name": "iPad Pro 13-inch (M5)", "runtime": "iOS-26-4-1"]), "iPad Pro 13-inch (M5) – iOS 26.4.1")
    }

    /// Device Hub lists the owner's iPhone beside the simulators and may show its screen in another window: agents get neither.
    func testOnlyTheScreenOfTheChosenSimulatorIsRead() throws {
        func window(_ title: String, _ text: String, sidebar: [Part] = []) -> Part {
            Part(role: "AXWindow", title: title, children: sidebar + [Part(children: [Part(subrole: "iOSContentGroup", children: [Part(role: "AXButton", title: text)])]),
                                                                      Part(subrole: "iOSContentGroup", children: [Part(role: "AXButton", title: text)])])
        }
        let list = [Part(role: "AXOutline", children: [Part(role: "AXStaticText", title: "the owner's iPhone")])]
        let app = Part(role: "AXApplication", children: [window("the owner's iPhone – iOS 27.3", "Pay", sidebar: list), window("iPhone 17 – iOS 27.3", "Add alarm")])
        let screen = try XCTUnwrap(SimulatorWindow.screen(app, title: "iPhone 17 – iOS 27.3"))
        XCTAssertEqual(screen.children.map(\.title), ["Add alarm"])
        XCTAssertNil(SimulatorWindow.screen(app, title: "iPhone Air – iOS 27.3"), "no window of this simulator: nothing, not another device")
    }

    func testAPointOutsideTheSimulatedScreenIsRefused() {
        let screen = CGRect(x: 100, y: 50, width: 200, height: 400)
        XCTAssertNoThrow(try SimulatorWindow.check(CGPoint(x: 150, y: 60), in: screen))
        for (point, area) in [(CGPoint(x: 90, y: 60), screen), (CGPoint(x: 150, y: 451), screen), (CGPoint(x: 150, y: 60), nil as CGRect?)] {
            XCTAssertThrowsError(try SimulatorWindow.check(point, in: area)) { XCTAssertTrue("\($0)".contains("outside the simulated screen"), "\($0)") }
        }
    }

    /// Device Hub passes on the key, not the character: "ym", sent as text without a key, arrived as "aa".
    func testTextIsTypedWithTheKeysThatCarryIt() throws {
        let typed = try XCTUnwrap(SimulatorWindow.strokes("Gym 6!\n"))
        XCTAssertEqual(typed.map { Int($0.code) }, [5, 16, 46, 49, 22, 18, 36])
        XCTAssertEqual(typed.map(\.shift), [true, false, false, false, false, true, false])
        XCTAssertEqual(SimulatorWindow.strokes("a?")?.map { Int($0.code) }, [0, 44])
    }

    func testTextWithoutKeysOfItsOwnIsPasted() {
        XCTAssertNil(SimulatorWindow.strokes("caf\u{e9}"))
        XCTAssertNil(SimulatorWindow.strokes("⏰"))
        XCTAssertEqual(SimulatorWindow.strokes("")?.count, 0)
    }
}
