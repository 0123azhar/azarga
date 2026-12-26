// What the studio keeps of a run of `swift test`. The texts are what Swift 6.4 printed, with other folders.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class TestOutputTests: Base {
    /// Two test targets: one with XCTest, one with Swift Testing.
    static let mixed = """
    Building for debugging...
    Build complete! (47.51 sec)
    Test Suite 'All tests' started at 2026-12-26 04:31:36.186.
    Test Suite 'HalfTests' started at 2026-12-26 04:31:36.192.
    Test Case '-[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp]' started.
    /tmp/two/Tests/OldTests/HalfTests.swift:5: error: -[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp] : XCTAssertEqual failed: ("2") is not equal to ("3")
    /tmp/two/Tests/OldTests/HalfTests.swift:5: error: -[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp] : XCTAssertEqual failed: ("3") is not equal to ("4")
    Test Case '-[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp]' failed (1.000 seconds).
    Test Case '-[OldTests.HalfTests testHalfOfFourIsTwo]' started.
    Test Case '-[OldTests.HalfTests testHalfOfFourIsTwo]' passed (0.001 seconds).
    Test Case '-[OldTests.HalfTests testNeedsANetwork]' started.
    /tmp/two/Tests/OldTests/HalfTests.swift:6: -[OldTests.HalfTests testNeedsANetwork] : Test skipped - no network here
    Test Case '-[OldTests.HalfTests testNeedsANetwork]' skipped (0.004 seconds).
    Test Suite 'All tests' failed at 2026-12-26 04:31:37.200.
    \t Executed 3 tests, with 1 test skipped and 2 failures (0 unexpected) in 1.005 (1.013) seconds
    ◇ Test run started.
    ↳ Testing Library Version: 6.4.4 (e8fb4ac7ece3c3e)
    ✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
    ◇ Test run started.
    ◇ Suite Halves started.
    ◇ Test halfOfTenIsFive() started.
    ◇ Test "half of nine is "five"" started.
    ➜ Test negative() skipped: "later"
    ◇ Test evenNumbers(_:) started.
    ◇ Test case passing 1 argument n → 2 to evenNumbers(_:) started.
    ✔ Test halfOfTenIsFive() passed after 0.001 seconds.
    ✘ Test "half of nine is "five"" recorded an issue at NewTests.swift:5:53: Expectation failed: half(9) == 5
    ↳ half(9) == 5 → false
    ↳   half(9) → 4
    ✘ Test evenNumbers(_:) recorded an issue with 1 argument n → 7 at NewTests.swift:6:62: Expectation failed: half(n) * 2 == n
    ↳   n → 7
    ✘ Test evenNumbers(_:) with 3 test cases failed after 0.001 seconds with 1 issue.
    ✘ Test "half of nine is "five"" recorded an issue at NewTests.swift:5:76: Expectation failed: half(11) == 6
    ✘ Test "half of nine is "five"" failed after 0.001 seconds with 2 issues.
    ✘ Suite Halves failed after 0.001 seconds with 3 issues.
    ✘ Test run with 4 tests in 1 suite failed after 0.001 seconds with 3 issues.
    Note: Some test targets reported failures:
      - OldTests (XCTest)
      - NewTests (Swift Testing)
    """

    // The last line, which was all that a failed check left behind, is "- NewTests (Swift Testing)": neither the owner nor the repair step read what had failed.
    func testAFailedRunSaysWhichTestsFailedAndWhy() {
        let told = Checks.told(Self.mixed, ok: false)
        XCTAssertEqual(told.summary, "2 passed, 3 failed, 2 skipped; testHalfOfAnOddNumberIsRoundedUp(): XCTAssertEqual failed: (\"2\") is not equal to (\"3\")"
            + "; “half of nine is \"five\"”: Expectation failed: half(9) == 5; evenNumbers(_:): Expectation failed: half(n) * 2 == n")
        XCTAssertEqual(told.errors.prefix(5).map { $0 }, [
            "/tmp/two/Tests/OldTests/HalfTests.swift:5: error: -[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp] : XCTAssertEqual failed: (\"2\") is not equal to (\"3\")",
            "/tmp/two/Tests/OldTests/HalfTests.swift:5: error: -[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp] : XCTAssertEqual failed: (\"3\") is not equal to (\"4\")",
            "✘ Test \"half of nine is \"five\"\" recorded an issue at NewTests.swift:5:53: Expectation failed: half(9) == 5 ↳ half(9) == 5 → false ↳ half(9) → 4",
            "✘ Test evenNumbers(_:) recorded an issue with 1 argument n → 7 at NewTests.swift:6:62: Expectation failed: half(n) * 2 == n ↳ n → 7",
            "✘ Test \"half of nine is \"five\"\" recorded an issue at NewTests.swift:5:76: Expectation failed: half(11) == 6",
        ])
        XCTAssertLessThanOrEqual(told.errors.count, 40)
        XCTAssertEqual(Track.why(told.summary), "3 tests fail, first: “half of an odd number is rounded up”")
        XCTAssertEqual(Track.why("1 passed, 1 failed, 0 skipped; “after the last tide, tomorrow's first one is shown”: Expectation failed"), "1 test fails: “after the last tide, tomorrow's first one is shown”")
        XCTAssertEqual(Track.why("1 passed, 1 failed, 0 skipped; evenNumbers(_:): Expectation failed"), "1 test fails: “even numbers”")
    }

    func testARunThatPassesSaysHowManyTests() {
        XCTAssertEqual(Checks.told("""
        \t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
        ◇ Test run started.
        ◇ Test "the next tide is the first one after now" started.
        ━ Test known() recorded a known issue at TideTests.swift:5:59: Expectation failed: half(9) == 5
        ✔ Test "the next tide is the first one after now" passed after 0.001 seconds.
        ━ Test known() passed after 0.001 seconds with 1 known issue.
        ✔ Test run with 2 tests in 0 suites passed after 0.001 seconds with 1 known issue.
        """, ok: true).summary, "2 passed, 0 failed, 0 skipped")
        XCTAssertEqual(Checks.told("all good\n\n", ok: true).summary, "all good")                                     // any other command: its last line
        XCTAssertEqual(Checks.told("", ok: true).summary, "no output")
    }

    // `swift test -q` prints only what failed, `--parallel` shows of XCTest only a counter and the cases that failed.
    func testQuietAndParallelRunsAreCountedToo() {
        XCTAssertEqual(Checks.told("""
        ◇ Test run started.
        ✘ Test evenNumbers(_:) recorded an issue with 1 argument n → 7 at NewTests.swift:6:62: Expectation failed: half(n) * 2 == n
        ✘ Test "half of nine" recorded an issue at NewTests.swift:5:53: Expectation failed: half(9) == 5
        ✘ Test "half of nine" recorded an issue at NewTests.swift:5:76: Expectation failed: half(11) == 6
        ✘ Test run with 4 tests in 1 suite failed after 0.001 seconds with 3 issues.
        """, ok: false).summary, "2 passed, 2 failed, 0 skipped; evenNumbers(_:): Expectation failed: half(n) * 2 == n; “half of nine”: Expectation failed: half(9) == 5")
        XCTAssertEqual(Checks.told("""
        [1/3] Testing OldTests.HalfTests/testHalfOfFourIsTwo
        [2/3] Testing OldTests.HalfTests/testHalfOfAnOddNumberIsRoundedUp
        [3/3] Testing OldTests.HalfTests/testHalfOfNothing
        Test Case '-[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp]' started.
        Test Case '-[OldTests.HalfTests testHalfOfAnOddNumberIsRoundedUp]' failed (0.297 seconds).
        \t Executed 1 test, with 2 failures (0 unexpected) in 0.297 (0.301) seconds
        ✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
        """, ok: false).summary, "2 passed, 1 failed, 0 skipped; testHalfOfAnOddNumberIsRoundedUp()")
    }

    func testACrashNamesTheTestThatWasRunning() {
        let log = """
        error: Process '/opt/swift/swiftpm-testing-helper --test-bundle-path /tmp/two/NewTests' exited with unexpected signal code 5
        ◇ Test run started.
        ◇ Test halfOfTenIsFive() started.
        ◇ Test neverComesBack() started.
        ✔ Test halfOfTenIsFive() passed after 0.002 seconds.
        Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range
        Note: Some test targets reported failures:
          - NewTests (Swift Testing)
        """
        let told = Checks.told(log, ok: false)
        XCTAssertEqual(told.summary, "1 passed, 0 failed, 0 skipped | crashed in neverComesBack(): Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range")
        XCTAssertEqual(told.errors.first, "Swift/ContiguousArrayBuffer.swift:695: Fatal error: Index out of range")
        XCTAssertEqual(RepairBrief.category(told.summary), "runtime")
        let two = log.replacingOccurrences(of: "✔ Test halfOfTenIsFive() passed after 0.002 seconds.\n", with: "")
        XCTAssertTrue(Checks.told(two, ok: false).summary.hasPrefix("0 passed, 0 failed, 0 skipped | crashed while halfOfTenIsFive(), neverComesBack() ran: Swift/"), Checks.told(two, ok: false).summary)
        XCTAssertEqual(Track.why("0 passed, 0 failed, 0 skipped | crashed in a(): Fatal error: gone"), "crashed in a(): Fatal error: gone")
    }

    // Swift's build system prints in colours even into a file, and first the whole command line of the compiler.
    func testAnErrorOfTheCompilerIsShownWithItsPlace() {
        let told = Checks.told("""
        [3 / 7] NewTests-product
        error: SwiftCompile normal arm64 /tmp/two/Tests/NewTests/NewTests.swift failed with a nonzero exit code. Command line:     cd /tmp/two
            builtin-SwiftPerFileCompile NewTests.swift
        /tmp/two/Tests/NewTests/NewTests.swift:3:40: error: cannot find 'halve' in scope
        1 | import Testing
        3 | @Test func halfOfTenIsFive() { #expect(halve(10) == 5) }
          |                                        `- error: cannot find 'halve' in scope
        error: Build failed
        error: fatalError
        """, ok: false)
        XCTAssertEqual(told.summary, "/tmp/two/Tests/NewTests/NewTests.swift:3:40: error: cannot find 'halve' in scope")
        XCTAssertEqual(told.errors.first, told.summary)
        XCTAssertEqual(Track.why(told.summary), "NewTests.swift:3: cannot find 'halve' in scope")
        XCTAssertEqual(RepairBrief.category(told.summary), "compile")
        XCTAssertEqual(Checks.told("checking\nboom", ok: false).summary, "boom")
        XCTAssertEqual(Checks.told("checking\nboom", ok: false).errors, ["checking", "boom"])
        // the tests pass, and what the script runs after them does not
        XCTAssertEqual(Checks.told("✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.\n3 files are not formatted", ok: false).summary, "2 passed, 0 failed, 0 skipped | 3 files are not formatted")
    }

    func testTheRecordOfACheckHoldsTheCountAndItsLogNoColours() throws {
        try project("demo", workdir: gitRepo())
        try Files.write(Files.join(tmp, "out.txt"), "\u{1b}[1;31m✘ Test\u{1b}[0;0m lost() recorded an issue at A.swift:1:2: Expectation failed: false\n✘ Test run with 3 tests in 0 suites failed after 0.001 seconds with 1 issue.\n")
        let wait = "sleep 30", cat = "cat '\(Files.join(tmp, "out.txt"))'"
        let checks: JSON = ["checks": [["name": "tests", "cmd": ["/bin/sh", "-c", J("\(cat); exit 1")]], ["name": "stuck", "cmd": ["/bin/sh", "-c", J("echo '◇ Test open() started.'; \(wait)")], "timeout": 1]]]
        try DB.x("UPDATE projects SET policy=? WHERE slug='demo'", checks.dump())
        let results = try Checks.run(try DB.project("demo")!, 1)
        XCTAssertEqual(results.map { $0["summary"].s }, ["2 passed, 1 failed, 0 skipped; lost(): Expectation failed: false", "hung: no exit after 1 s, killed; still running: open()"])
        XCTAssertEqual(results[0]["errors"].strings.first, "✘ Test lost() recorded an issue at A.swift:1:2: Expectation failed: false")
        let row = try DB.one("SELECT summary, log_path FROM evidence WHERE check_name='tests'")!
        XCTAssertEqual(row["summary"].s, results[0]["summary"].s)
        XCTAssertEqual(Files.read(row["log_path"].s)?.contains("\u{1b}"), false)
        let shown = Activity.tail(1)                                                       // the owner sees it while it runs
        for s in ["🛠 tests: /bin/sh -c cat", "✗ tests: 2 passed, 1 failed", "✗ stuck: hung"] { XCTAssertTrue(shown.contains(s), shown) }
    }
}
