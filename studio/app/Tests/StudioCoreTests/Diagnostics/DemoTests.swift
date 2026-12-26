// `studio demo`: the whole story with a check that is quicker than the compiler, and the code of the script with the real one.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class DemoTests: Base {
    private let saved = (Demo.pace, Demo.check, Demo.typed, Demo.terminal, Demo.goOn, Workbench.say), called = Demo.called
    private var said: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        Demo.pace = 0
        Demo.called = "./studio"
        Demo.terminal = { true }
        Workbench.say = { [unowned self] in said.append($0) }
        // Finds what the tests of the package find, in the words of Swift Testing.
        Demo.check = ["/bin/sh", "-c", #"""
        bad() { echo "✘ Test \"$1\" recorded an issue at T.swift:1:1: Expectation failed: no"; echo "✘ Test run with 4 tests in 0 suites failed after 0.1 seconds with 1 issue."; exit 1; }
        code=Sources/Tides/NextTide.swift
        grep -q isDate $code && bad "after the last tide of today, tomorrow's first one is shown"
        test -f Tests/TidesTests/ClockTests.swift && ! grep -q "clock.timeZone = zone" $code && bad "the time is the harbour's own, wherever the user is"
        echo "✔ Test run with 4 tests in 0 suites passed after 0.1 seconds."
        """#]
    }

    override func tearDownWithError() throws {
        (Demo.pace, Demo.check, Demo.typed, Demo.terminal, Demo.goOn, Workbench.say) = saved
        Demo.called = called
        try super.tearDownWithError()
    }

    private func mark(_ home: String = Config.gsHome()) throws { try Files.write(Files.join(home, Scratch.mark), #"{"name": "demo", "demo": true}"#) }

    /// The lines of the story, "Tests ✗ 1 test fails: …".
    private func play(_ answers: String...) throws -> (story: [String], out: CLI.Out) {
        try mark()
        let open = Locked(answers)
        Demo.typed = { _ in open.v.isEmpty ? nil : open.v.removeFirst() }
        var o = CLI.Out()
        try Demo.play(window: false, &o)
        return (said.filter { Rx("^  \\w+ +[✓✗] ").test($0) }.map { $0.split(separator: " ").joined(separator: " ") }, o)
    }

    /// The visitor says no, with a reason, and the work goes on from there. That ended the program at first.
    func testTheWholeStoryWithBothAnswers() throws {
        let (story, o) = try play("n", "Too many words", "y")
        XCTAssertEqual(story, [
            "Plan ✓ One function finds the next tide, one line shows it.",
            "Build ✓ The next tide of the day, and the line that shows it, with 3 tests.",
            "Tests ✗ 1 test fails: “after the last tide of today, tomorrow's first one is shown” (3 pass)",
            "Build ✓ The search goes on after midnight.",
            "Tests ✓ 4 tests pass",
            "Review ✗ The time is shown in the time zone of the user, not of the harbour",
            "Build ✓ The clock has the harbour's time zone.",
            "Tests ✓ 4 tests pass",
            "Review ✓ The line shows the harbour's own time now, and a test proves it.",
            "You ✗ you say: “Too many words”",
            "Build ✓ The time comes first now.",
            "Tests ✓ 4 tests pass",
            "Review ✓ Only the words have changed, and every test still passes.",
            "You ✓ you say that it is so",
            "Proof ✓ 3 of 3 goals are proven",
        ])
        XCTAssertTrue(o.text.hasPrefix("OK: all 3 goals are proven"), o.text)
        let asked = said.filter { $0.contains("It prints") }
        XCTAssertEqual(asked.map { $0.contains("“High tide at 17:30") }, [true, false], "each question shows the line as it is now: \(asked)")
        XCTAssertTrue(o.text.contains("your own answer, #"), o.text)
        try named(o.text, ["doctor", "adopt", "scratch"])
        let id = try XCTUnwrap(DB.one("SELECT id FROM work"))["id"].int
        XCTAssertEqual(try Track.plan(id).stations.map(\.name), ["Plan", "Build", "Tests", "Review", "You", "Proof"], "nothing here runs on a device")
        let shown = try Track.plan(id).at(.infinity).goals.map(\.by)
        XCTAssertTrue(shown.count == 3 && shown[2].hasSuffix(" and you") && !shown.joined().contains("device"), "\(shown)")
        // The review's test failed before the repair, on record.
        XCTAssertEqual(try DB.q("SELECT result FROM evidence WHERE kind='command' ORDER BY id").map { $0["result"].s }, ["fail", "pass", "fail", "pass", "pass"])
        XCTAssertEqual(Git.run(try XCTUnwrap(DB.project(Demo.app))["workdir"].s, "status", "--porcelain"), "", "all of it is committed")
    }

    /// Other work in the demo, asked for in its window, ends with a word about how to go on.
    func testItKnowsOnlyItsOwnStory() throws {
        try mark()
        _ = try Demo.prepare()
        let id = try Projects.enqueue(Demo.app, "feature", "Draw a chart")
        var data: JSON = ["status": "simulated", "summary": "simulated"]
        var spec = RunSpec(prompt: "", cwd: tmp)
        spec.workId = id
        spec.node = "build"
        DemoScript.answer(spec, &data)
        XCTAssertEqual(data["status"].s, "blocked")
        XCTAssertTrue(data["blocked_reason"].s.contains("`studio doctor`"), data.dump())
    }

    /// A visitor has no `studio` on the path yet, so a command stands there as the demo itself was started, and can be copied.
    private func named(_ text: String, _ commands: [String], as me: String = Demo.me, line: UInt = #line) throws {
        let found = text.components(separatedBy: me + " ").dropFirst().map { String($0.prefix { $0.isLetter || $0 == "-" }) }
        XCTAssertEqual(found, commands, text, line: line)
        XCTAssertEqual(found.filter { name in !CLI.commands.contains { $0.name == name } }, [], "`studio help` lists the commands there are", line: line)
    }

    func testItsCommandsCanBeCopied() throws {
        Demo.called = ".build/debug/studio"
        XCTAssertEqual(Demo.me, ".build/debug/studio")
        let (_, o) = try play("q")
        try named(o.text, ["demo", "scratch"])
        Demo.called = "/Applications/Game Studio.app/Contents/MacOS/studio"
        XCTAssertEqual(Demo.me, "'/Applications/Game Studio.app/Contents/MacOS/studio'")
    }

    func testWithNobodyToAnswerItEnds() throws {
        Demo.terminal = { false }
        let (story, o) = try play()
        XCTAssertEqual(story.last, "Review ✓ The line shows the harbour's own time now, and a test proves it.")
        XCTAssertTrue(o.text.hasPrefix("OK: 2 of 3 goals are proven"), o.text)
    }

    /// It has a studio of its own. A new one takes the place of the last, and never of anything else.
    func testItsHome() throws {
        var went: [(String, [String])] = [], o = CLI.Out()
        Demo.goOn = { went.append(($0, $1)) }
        try Demo.command(try CLI.Args(["--no-window"], ["no-window": false]), &o)
        let home = Files.join(Scratch.dir(), "demo")
        XCTAssertEqual(went.map(\.0), [home])
        XCTAssertEqual(went.map(\.1), [["demo", "--no-window"]])
        XCTAssertEqual(JSON.parse(Files.read(Files.join(home, Scratch.mark)))?["demo"], true)
        XCTAssertFalse(Demo.here, "the studio it was started in is none")

        try Files.write(Files.join(home, "old.txt"), "of the last demo")
        XCTAssertEqual(try Demo.home(), home)
        XCTAssertFalse(Files.exists(Files.join(home, "old.txt")))
        try Files.write(Files.join(home, Scratch.mark), #"{"name": "demo", "copy": true}"#)
        XCTAssertThrowsError(try Demo.home()) { XCTAssertTrue("\($0)".contains("is no demo"), "\($0)") }
        XCTAssertTrue(Files.exists(home))
    }

    /// What the script writes, compiled and tested for real: at first exactly one test fails, and at the end none.
    func testTheCodeOfTheScriptIsReal() throws {
        try mark()
        Demo.check = ["swift", "test"]
        let id = try Demo.prepare(), p = try XCTUnwrap(DB.project(Demo.app)), dir = p["workdir"].s
        func step(_ node: String) {
            var spec = RunSpec(prompt: "", cwd: dir), data: JSON = [:]
            spec.workId = id
            spec.node = node
            DemoScript.answer(spec, &data)
        }
        func tests() throws -> String { try Checks.run(p, id)[0]["summary"].s }
        step("build")
        XCTAssertEqual(try tests().prefix(82), "3 passed, 1 failed, 0 skipped; “after the last tide of today, tomorrow's first one")
        step("debug")
        step("qa")                                                  // adds the test of the clock
        step("debug")                                               // sees it fail first, or not: this Mac can be in one of the two places
        XCTAssertEqual(try tests(), "5 passed, 0 failed, 0 skipped")
        step("debug")                                               // the visitor wants other words
        XCTAssertEqual(try tests(), "5 passed, 0 failed, 0 skipped")
    }
}

/// The demo from the window, for somebody who has no terminal open, and what the studio says while nothing waits.
final class FirstStepsTests: Base {
    private let started = Demo.start
    override func tearDownWithError() throws { Demo.start = started; try super.tearDownWithError() }

    func testTheWindowStartsTheDemoOnceAndSaysWhatComes() throws {
        var starts = 0
        Demo.start = { starts += 1; return true }
        XCTAssertTrue(try Demo.launch().contains("needs no account and costs nothing"))
        XCTAssertEqual(starts, 1)
        Demo.start = { false }
        XCTAssertThrowsError(try Demo.launch()) { XCTAssertTrue("\($0)".contains("could not be started"), "\($0)") }
        let said = AppState.change("Demo") { _ = try Demo.launch() }
        XCTAssertFalse(said["ok"].truthy, "the button says it, too")
    }

    /// "Scheduler stopped" was the first thing that a new owner read, and sounded like a fault.
    func testAnEmptyStudioDoesNotSoundLikeAFault() throws {
        XCTAssertEqual(try Decide.statusLine(), "Nothing is waiting. The studio starts by itself when there is work to do.")
    }
}
