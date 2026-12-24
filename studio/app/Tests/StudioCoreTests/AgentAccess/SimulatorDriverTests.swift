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
        let usual = SimulatorDriver.ask                          // it said "set to 80%", and the slider stood at 88
        for (at, said) in [(0.804, "set AXSlider \"Volume\" to 80%"), (0.88, "moved AXSlider \"Volume\" towards 80%: it is at 88% now")] {
            SimulatorDriver.ask = { d, c in c["do"].s == "slide" ? ["done": true, "at": .double(at)] : try usual(d, c) }
            XCTAssertEqual(try UIDrive.type("demo", "80%", id: nil, label: "Volume"), said)
        }
        SimulatorDriver.ask = usual
        XCTAssertThrowsError(try UIDrive.type("demo", "loud", id: nil, label: "Volume")) { XCTAssertTrue("\($0)".contains("0 to 100"), "\($0)") }
        XCTAssertEqual(steps.map { $0["do"].s }, ["wheel", "slide"])
        XCTAssertEqual(steps[1]["to"].dbl, 0.8)
    }

    /// The first of two like fields stayed empty, so the text in the second counted as lost, and was typed again.
    func testTextInTheSecondOfTwoLikeFieldsArrived() throws {
        func fields(_ values: [String]) -> JSON { shown(values.enumerated().map { part(49, "", $1, 1, [20, 100 + 50 * Double($0), 360, 20], placeholder: "Reps") }) }
        try session(fields(["", ""]), fields(["", ""]), fields(["", "12"]))
        _ = UIDrive.view("demo")
        XCTAssertEqual(try UIDrive.type("demo", "12", id: 1, label: ""), "typed 2 characters")
        XCTAssertEqual(steps[0]["y"].dbl, 160)
    }

    func testAnExactNameOutOfSightIsNotTakenForALongerOneInSight() throws {
        try session(shown([part(9, "Delete all data", "", 1, [20, 300, 360, 40]), part(9, "Delete", "", 1, [20, 1200, 360, 40])]))
        XCTAssertThrowsError(try UIDrive.tap("demo", id: nil, label: "Delete", x: nil, y: nil)) { XCTAssertTrue("\($0)".contains("ui_scroll"), "\($0)") }
        XCTAssertEqual(steps, [])
        XCTAssertEqual(try UIDrive.tap("demo", id: nil, label: "all data", x: nil, y: nil), "tapped AXButton \"Delete all data\" at 200,320")
    }

    func testEveryNamedPartIsListed() throws {
        try session(shown([part(21, "Demo", "", 1, [0, 0, 400, 60]), part(1, "Volume dial", "40", 1, [20, 100, 100, 100]), part(1, "", "", 1, [0, 0, 400, 800]), part(35, "Upload", "40%", 1, [20, 300, 100, 10]),
                           part(1, "Vertical scroll bar, 2 pages", "0%", 1, [370, 100, 30, 600]), part(34, "", "page 1 of 3", 1, [20, 700, 100, 10])]))
        XCTAssertEqual(UIDrive.view("demo").1, """
        0 Group "Volume dial" = "40" @70,150
        1 ProgressIndicator "Upload" = "40%" @70,305
        2 PageIndicator = "page 1 of 3" @70,705
        """)
    }

    /// A SwiftUI menu is a button with a name around one without. A reviewer reported the inner one as "an extra button with no label".
    func testAMenuIsOneButton() throws {
        try session(shown([part(9, "Sound", "Built-in tone", 1, [20, 100, 360, 52]), part(9, "", "", 2, [40, 116, 320, 20]), part(48, "Sound", "", 3, [40, 116, 49, 20]),
                           part(75, "Row", "", 1, [20, 200, 360, 52]), part(9, "", "", 2, [330, 210, 40, 30]), part(9, "", "", 1, [20, 300, 40, 40]),
                           part(9, "Card", "", 1, [20, 400, 360, 80]), part(9, "", "", 2, [340, 405, 30, 30])]))
        XCTAssertEqual(UIDrive.view("demo").1, """
        0 Button "Sound" = "Built-in tone" @200,126
        1 Button @350,225
        2 Cell "Row" @200,226
        3 Button @40,320
        4 Button @355,420
        5 Button "Card" @200,440
        """, "a button without a name in a row, on a card or by itself is a fault to be seen")
    }

    /// The test in the simulator, for `ask`: a process that runs, and a folder that nobody reads.
    private func silentDriver(_ command: String = "sleep 60") throws -> () -> [Process] {
        addTeardownBlock { [was = (SimulatorDriver.begin, SimulatorDriver.patience)] in (SimulatorDriver.begin, SimulatorDriver.patience) = was }
        var all: [Process] = []
        SimulatorDriver.patience = 0.6
        SimulatorDriver.begin = { [tmp] _ in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command + "; true"]
            p.currentDirectoryURL = URL(fileURLWithPath: tmp)
            try p.run()
            all.append(p)
            var r: JSON = ["dir": J(tmp)]
            StoredProcess.remember(p.processIdentifier, in: &r)
            return r
        }
        return { all }
    }

    private func commands() -> [String] { Files.ls(tmp).filter { $0.hasSuffix(".cmd") } }

    /// Its command stayed in the folder and would have been done later, after the agent had sent it again; and the hung test stayed for good.
    func testADriverThatDoesNotAnswerIsEndedWithItsCommand() throws {
        let started = try silentDriver()
        XCTAssertThrowsError(try SimulatorDriver(udid: "U", bundle: "b").key("return", held: [])) { XCTAssertTrue("\($0)".contains("did not answer"), "\($0)") }
        XCTAssertEqual(commands(), [])
        XCTAssertEqual(started().count, 1)
        started()[0].waitUntilExit()                                              // it was ended: this would take a minute
    }

    func testAStepIsSentAgainOnlyWhenNobodyTookIt() throws {
        let idle = try silentDriver("sleep 0.1")
        XCTAssertThrowsError(try SimulatorDriver(udid: "U", bundle: "b").key("return", held: []))
        XCTAssertEqual(idle().count, 2, "the first had ended by itself: once more")
        for f in commands() { try FileManager.default.removeItem(atPath: Files.join(tmp, f)) }
        let taken = try silentDriver("sleep 0.2; rm -f *.cmd")
        XCTAssertThrowsError(try SimulatorDriver(udid: "U", bundle: "b").key("return", held: [])) { XCTAssertTrue("\($0)".contains("may have been done"), "\($0)") }
        XCTAssertEqual(taken().count, 1)
    }

    /// The tests of one app lost the screen to the driver that another app's review started meanwhile.
    func testNoDriverStartsWhileTestsRunInItsSimulator() throws {
        let first = try SimulatorDriver.Hold("U"), second = try SimulatorDriver.Hold("U")
        XCTAssertFalse(SimulatorDriver.free("U", wait: 0))
        XCTAssertTrue(SimulatorDriver.free("V", wait: 0))
        XCTAssertThrowsError(try SimulatorDriver(udid: "U", bundle: "b").start(wait: 0)) { XCTAssertTrue("\($0)".contains("tests"), "\($0)") }
        first.release()
        XCTAssertFalse(SimulatorDriver.free("U", wait: 0))
        second.release()
        XCTAssertTrue(SimulatorDriver.free("U", wait: 0))
    }

    // A new simulator asked about the Mac's keyboard at the first key press, over the app. It must have seen every kind, not only this Mac's.
    func testASimulatorKnowsEveryKeyboard() {
        let c = SimulatorDriver.knowsKeyboards("U")
        XCTAssertEqual(c.prefix(4), ["xcrun", "simctl", "spawn", "U"])
        XCTAssertEqual(c.filter { Int($0) != nil }.count, 41)
        XCTAssertTrue(c.contains("13") && c.contains("33"), "ISO and US keyboards")
        XCTAssertEqual(Array(c.suffix(2)), ["-int", "40"])
    }

    func testKeys() throws {
        try session(shown(form))
        for k in ["Return", "command+Shift+z", "é"] { XCTAssertEqual(try UIDrive.key("demo", k), "pressed \(k)") }
        XCTAssertEqual(steps.map { [$0["do"].s, $0["text"].s] + $0["held"].strings }, [["key", "return"], ["key", "z", "cmd", "shift"], ["type", "é"]])
        steps = []                                               // an agent that wanted to see the app's icon tried the Simulator's own shortcut, and the app stayed in front
        for k in ["home", "Cmd+Shift+H"] { XCTAssertEqual(try UIDrive.key("demo", k), "on the Home Screen") }
        XCTAssertEqual(try UIDrive.key("demo", "shift+home"), "pressed shift+home", "that selects text")
        XCTAssertEqual(steps.map { $0["do"].s }, ["home", "home", "key"])
        XCTAssertThrowsError(try UIDrive.key("demo", "cmd+é"))
        SimulatorDriver.ask = { _, _ in ["error": "Failed to synthesize event: Neither element nor any descendant has keyboard focus. Event dispatch snapshot: …"] }
        XCTAssertThrowsError(try UIDrive.type("demo", "x", id: nil, label: "")) { XCTAssertTrue("\($0)".contains("tap one first"), "\($0)") }
    }

    /// iOS left its keyboard open after Return, over half of the app. The driver leaves the app for a moment, and the agent has to know.
    func testAKeyboardThatIOSLeftOpenIsReported() throws {
        try session(shown(form))
        let usual = SimulatorDriver.ask
        SimulatorDriver.ask = { d, c in c["do"].s == "key" ? ["done": true, "left_over": true] : try usual(d, c) }
        XCTAssertEqual(try UIDrive.key("demo", "return"), "pressed return; iOS had left its keyboard open, so the app went to the Home Screen and back for a moment")
    }

    /// On a busy Mac the first tap opened the keyboard, but the field did not get it.
    func testAFieldThatDidNotGetTheKeyboardIsTappedOnceMore() throws {
        try session(shown(form))
        let usual = SimulatorDriver.ask
        var refusals = 1
        SimulatorDriver.ask = { d, c in
            let r = try usual(d, c)
            guard c["do"].s == "type", refusals > 0 else { return r }
            refusals -= 1
            return ["error": "Neither element nor any descendant has keyboard focus."]
        }
        shows = [shown(form), shown([part(49, "", "Milk", 1, [20, 300, 360, 20], placeholder: "Name")] + form.dropFirst())]
        _ = try UIDrive.type("demo", "Milk", id: nil, label: "Name")
        XCTAssertEqual(steps.map { $0["do"].s }.filter { $0 != "look" }, ["tap", "type", "tap", "type"])
        (steps, refusals) = ([], 9)
        XCTAssertThrowsError(try UIDrive.type("demo", "Milk", id: nil, label: "Name")) { XCTAssertTrue("\($0)".contains("tap one first"), "\($0)") }
        XCTAssertEqual(steps.filter { $0["do"].s == "type" }.count, 2, "once more, not for ever")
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
        XCTAssertEqual(steps.map { [$0["y"].dbl, $0["to"].dbl, $0["speed"].dbl] }, [[555, 595, 100]], "this wheel is what to turn")
        steps = []
        XCTAssertEqual(try UIDrive.scroll("demo", dy: 200, id: nil, label: "Hour"), "scrolled 200")
        XCTAssertEqual(steps.map { [$0["y"].dbl, $0["to"].dbl] }, [[555, 345]], "in one drag: it stops at a row after each")
        steps = []
        XCTAssertEqual(try UIDrive.scroll("demo", dy: -400, id: nil, label: "Hour"), "scrolled -400")
        XCTAssertEqual(steps.map { [$0["y"].dbl, $0["to"].dbl] }, [[508, 799], [555, 684]], "it begins on the wheel, whatever the way")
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
