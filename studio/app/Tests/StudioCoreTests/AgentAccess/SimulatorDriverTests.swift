@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

/// The app in the simulator was read and tapped through the window that shows it: not at all while the Mac was locked, with the owner's mouse
/// otherwise, and never past a question of the system.
final class SimulatorDriverTests: Base {
    private var steps: [JSON] = [], shows: [JSON] = []

    /// type, label, value, depth, frame
    private func part(_ t: Int, _ label: String = "", _ value: String = "", _ d: Int, _ f: [Double], placeholder: String = "") -> JSON {
        ["t": .int(t), "l": J(label), "v": J(value), "d": .int(d), "p": J(placeholder), "i": "", "f": J(f)]
    }

    private func shown(_ parts: [JSON], _ more: JSON = [:]) -> JSON {
        var r: JSON = ["w": 400, "h": 800, "front": true, "asked": false, "elements": .array([part(2, "Demo", "", 0, [0, 0, 400, 800])] + parts)]
        for (k, v) in more.obj { r[k] = v }
        return r
    }

    /// A session of an app that runs (this process) on a locked Mac, and a simulator that answers with `shows`, the last one again and again.
    private func session(_ screens: JSON...) throws {
        if try DB.project("demo") == nil { _ = try Projects.new("Demo", parent: tmp, scaffold: false) }
        addTeardownBlock { [was = (UIDrive.locked, SimulatorDriver.ask)] in (UIDrive.locked, SimulatorDriver.ask) = was; UIDrive.listed = [:] }
        UIDrive.locked = { true }
        UIDrive.listed = [:]
        shows = screens
        SimulatorDriver.ask = { [unowned self] d, c in
            XCTAssertEqual([d.udid, d.bundle, c["app"].s], ["U", "com.example.demo", "com.example.demo"])
            guard c["do"].s == "look" else { steps.append(c); return ["done": true] }
            return shows.count > 1 ? shows.removeFirst() : shows[0]
        }
        var s: JSON = ["platform": "ios-sim", "udid": "U", "bundle": "com.example.demo", "driver": true]
        StoredProcess.remember(getpid(), in: &s)
        try Files.write(UIDrive.sessionPath("demo"), s.dump())
    }

    private var form: [JSON] {
        [part(49, "", "Name", 1, [20, 300, 360, 20], placeholder: "Name"),
         part(75, "", "", 1, [16, 340, 370, 52]), part(40, "Snooze", "0", 2, [16, 340, 370, 52]), part(48, "Snooze", "", 3, [36, 356, 57, 20]), part(40, "", "0", 3, [305, 352, 63, 28]),
         part(38, "Hour", "", 1, [36, 500, 330, 110]), part(39, "", "7 h", 2, [36, 500, 330, 110]),
         part(9, "Save", "", 1, [20, 700, 360, 40]), part(48, "Save", "", 2, [180, 705, 40, 20]),
         part(9, "Delete", "", 1, [20, 1200, 360, 40]),
         part(9, "Add", "", 1, [350, 60, 30, 40])]
    }

    func testAScreenIsListedByPlaceAsAPersonWouldNameIt() throws {
        try session(shown(form))
        let (ok, text) = UIDrive.view("demo")
        XCTAssertTrue(ok)
        XCTAssertEqual(text, """
        0 Button "Add" @365,80
        1 TextField "Name" @200,310
        2 Switch "Snooze" = "0" @336,366
        3 PickerWheel "Hour" = "7 h" @201,555
        4 Button "Save" @200,720
        Not in sight, ui_scroll first: "Delete"
        """)
        XCTAssertTrue(UIDrive.view("demo", query: "wheel").1.hasPrefix("3 PickerWheel"), "a filter does not change the numbers")
    }

    func testTheMacIsNotUsed() throws {
        try session(shown(form))
        XCTAssertEqual(try UIDrive.tap("demo", id: nil, label: "Save", x: nil, y: nil), "tapped AXButton \"Save\" at 200,720")
        XCTAssertEqual(try UIDrive.tap("demo", id: nil, label: "Snooze", x: nil, y: nil), "tapped AXSwitch \"Snooze\" at 336,366", "the middle of its row does nothing")
        XCTAssertEqual(steps.map { [$0["x"].dbl, $0["y"].dbl] }, [[200, 720], [336.5, 366]])
        XCTAssertNil(Privacy.session(), "there is no screen in use to warn the owner about")
        XCTAssertThrowsError(try UIDrive.tap("demo", id: nil, label: "Delete", x: nil, y: nil)) { XCTAssertTrue("\($0)".contains("ui_scroll"), "\($0)") }
        XCTAssertThrowsError(try UIDrive.tap("demo", id: nil, label: "", x: 400, y: 10)) { XCTAssertTrue("\($0)".contains("400 x 800"), "\($0)") }
        XCTAssertThrowsError(try UIDrive.tap("demo", id: nil, label: "", x: nil, y: nil)) { XCTAssertTrue("\($0)".contains("id or label"), "\($0)") }
        XCTAssertEqual(steps.count, 2)
    }

    func testTheOwnersStopHoldsHereToo() throws {
        try session(shown(form))
        try Privacy.stop()
        for act in [{ _ = try UIDrive.tap("demo", id: nil, label: "Save", x: nil, y: nil) }, { _ = try UIDrive.type("demo", "x", id: nil, label: "") }, { _ = try UIDrive.key("demo", "return") },
                    { _ = try UIDrive.scroll("demo", dy: 100, id: nil, label: "") }] as [() throws -> Void] {
            XCTAssertThrowsError(try act()) { XCTAssertTrue("\($0)".contains("owner stopped"), "\($0)") }
        }
        XCTAssertEqual(steps, [])
    }

    /// A list grew by a row between the look and the tap: number 1 was then another alarm.
    func testANumberMeansWhatItMeantAtTheLastLook() throws {
        func rows(_ names: [String]) -> JSON { shown(names.enumerated().map { part(9, $1, "", 1, [20, 100 + 50 * Double($0), 360, 40]) }) }
        try session(rows(["Work", "Gym"]), rows(["New", "Work", "Gym"]), rows(["New", "Work"]))
        _ = UIDrive.view("demo")
        XCTAssertEqual(try UIDrive.tap("demo", id: 1, label: "", x: nil, y: nil), "tapped AXButton \"Gym\" at 200,220")
        XCTAssertThrowsError(try UIDrive.tap("demo", id: 1, label: "", x: nil, y: nil)) { XCTAssertTrue("\($0)".contains("has changed") && "\($0)".contains("Gym"), "\($0)") }
        XCTAssertThrowsError(try UIDrive.tap("demo", id: 7, label: "", x: nil, y: nil)) { XCTAssertTrue("\($0)".contains("no element 7"), "\($0)") }
        XCTAssertEqual(steps.count, 1)
    }

    func testWhatIsUnderTheKeyboardIsNotInSight() throws {
        try session(shown(form + [part(4, "", "", 1, [0, 0, 400, 800]), part(1, "", "", 2, [0, 480, 400, 320]), part(9, "Done", "", 3, [340, 484, 50, 40]), part(9, "", "", 3, [0, 484, 40, 40]),
                                  part(1, "", "", 3, [0, 530, 400, 200]), part(19, "", "", 4, [0, 530, 400, 200]), part(9, "Dictate", "", 3, [330, 740, 60, 60]),
                                  part(1, "", "", 1, [0, 0, 400, 800]), part(48, "After", "", 2, [20, 200, 100, 20]),
                                  part(9, "Above the keys", "", 2, [20, 490, 100, 20]), part(9, "Below the keys", "", 2, [20, 760, 100, 20])]))
        XCTAssertEqual(UIDrive.view("demo").1, """
        0 Button "Add" @365,80
        1 StaticText "After" @70,210
        2 TextField "Name" @200,310
        3 Switch "Snooze" = "0" @336,366
        4 Button "Done" @365,504
        Not in sight, ui_scroll first: "Above the keys", "Hour", "Save", "Below the keys", "Delete"
        """)
    }

    func testAQuestionOfTheSystemAndAnotherAppAreNamed() throws {
        try session(shown([part(9, "Allow", "", 1, [200, 400, 100, 40])], ["asked": true]), shown([part(44, "Safari", "", 1, [20, 400, 60, 60])], ["front": false]), ["error": "the app is not running"])
        XCTAssertTrue(UIDrive.view("demo").1.hasPrefix("(a question of the system covers the app"))
        XCTAssertTrue(UIDrive.view("demo").1.hasPrefix("(the app is in the background"))
        XCTAssertFalse(UIDrive.view("demo").0)
    }

    func testTypingIsCheckedAndAWheelIsSet() throws {
        try session(shown(form))
        XCTAssertThrowsError(try UIDrive.type("demo", "Gym", id: nil, label: "Name")) { XCTAssertTrue("\($0)".contains("did not reach"), "\($0)") }
        let typed = shown([part(49, "", "Gym", 1, [20, 300, 360, 20], placeholder: "Name")])
        try session(shown(form), typed)
        XCTAssertEqual(try UIDrive.type("demo", "Gym", id: nil, label: "Name"), "typed 3 characters")
        steps = []
        try session(shown(form + [part(33, "Volume", "50%", 1, [20, 420, 360, 30])]))
        XCTAssertEqual(try UIDrive.type("demo", "11 h", id: nil, label: "Hour"), "set AXPickerWheel \"Hour\" to 11 h")
        XCTAssertEqual(try UIDrive.type("demo", "80%", id: nil, label: "Volume"), "set AXSlider \"Volume\" to 80%")
        XCTAssertThrowsError(try UIDrive.type("demo", "loud", id: nil, label: "Volume")) { XCTAssertTrue("\($0)".contains("0 to 100"), "\($0)") }
        XCTAssertEqual(steps.map { $0["do"].s }, ["wheel", "slide"])
        XCTAssertEqual(steps[1]["to"].dbl, 0.8)
    }

    func testKeys() throws {
        try session(shown(form))
        for k in ["Return", "command+Shift+z", "é"] { XCTAssertEqual(try UIDrive.key("demo", k), "pressed \(k)") }
        XCTAssertEqual(steps.map { [$0["do"].s, $0["text"].s] + $0["held"].strings }, [["key", "return"], ["key", "z", "cmd", "shift"], ["type", "é"]])
        XCTAssertThrowsError(try UIDrive.key("demo", "cmd+é"))
        SimulatorDriver.ask = { _, _ in ["error": "Failed to synthesize event: Neither element nor any descendant has keyboard focus. Event dispatch snapshot: …"] }
        XCTAssertThrowsError(try UIDrive.type("demo", "x", id: nil, label: "")) { XCTAssertTrue("\($0)".contains("tap one first"), "\($0)") }
    }

    /// The first version began in the middle of the screen, on a wheel: it set another hour and did not scroll.
    func testAScrollDoesNotTurnAWheel() throws {
        try session(shown(form))
        XCTAssertEqual(try UIDrive.scroll("demo", dy: 500, id: nil, label: ""), "scrolled 500")
        XCTAssertEqual(steps.map { $0["do"].s }, ["drag", "drag"])
        for s in steps {
            XCTAssertFalse((496...614).contains(s["y"].dbl) && (32...370).contains(s["x"].dbl), "\(s)")
            XCTAssertTrue((0...800).contains(s["to"].dbl) && s["y"].dbl <= 700, "\(s)")
        }
        XCTAssertEqual(steps.reduce(0) { $0 + $1["y"].dbl - $1["to"].dbl }, 520, "iOS takes the first 10 points of each for a tap")
        steps = []
        XCTAssertEqual(try UIDrive.scroll("demo", dy: -30, id: nil, label: "Hour"), "scrolled -30")
        XCTAssertEqual(steps.map { [$0["y"].dbl, $0["to"].dbl] }, [[540, 580]], "this wheel is what to turn")
        XCTAssertEqual(SimulatorDriver.drag(100, nil, SimulatorDriver.screen(shown([part(39, "", "7", 1, [0, 0, 390, 800])]))).x, 394, "a wheel everywhere: beside it")
        XCTAssertThrowsError(try { self.shows = [shown([], ["w": 0, "h": 0])]; _ = try UIDrive.scroll("demo", dy: 100, id: nil, label: "") }())
    }

    /// It wrote its "quit" into the folder that the studio happened to run in.
    func testNoDriverThatRunsMeansNothingToStop() throws {
        try Files.mkdir(SimulatorDriver.home)
        let here = FileManager.default.currentDirectoryPath, before = Files.ls(here)
        SimulatorDriver.stop("U")
        try Files.write(Files.join(SimulatorDriver.home, "run-U.json"), (["pid": 1, "pid_started": 5, "dir": J(SimulatorDriver.home)] as JSON).dump())    // it ended, and its number went to another
        SimulatorDriver.stop("U")
        XCTAssertEqual(Files.ls(here), before)
        XCTAssertEqual(Files.ls(SimulatorDriver.home).filter { $0.hasSuffix(".cmd") }, [])
    }

    func testTheProjectIsOneThatXcodeCanRead() throws {
        let dir = Files.join(tmp, "driver")
        try SimulatorDriverProject.write(to: dir)
        let r = Sh.run(["plutil", "-lint", Files.join(dir, "Driver.xcodeproj", "project.pbxproj")], timeout: 20)
        XCTAssertTrue(r.ok, r.text)
        _ = try XMLDocument(contentsOf: URL(fileURLWithPath: Files.join(dir, "Driver.xcodeproj", "xcshareddata", "xcschemes", "Driver.xcscheme")))
        XCTAssertNotEqual(SimulatorDriverProject.id(xcode: "18A1"), SimulatorDriverProject.id(xcode: "18A2"))
    }
}
