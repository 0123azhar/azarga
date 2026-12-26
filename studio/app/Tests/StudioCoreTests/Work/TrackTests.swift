// A work item on its way through the pipeline: what an owner who watches sees at each moment, from the log, the steps, the checks and the commits.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class TrackTests: WorkflowBase {
    private func texts(_ log: String) -> [String] { Track.merged(Track.events(log, written: 1_800_000_000)).map(\.text) }

    func testTheLogInWordsForAPerson() {
        let log = """
        [09:00:00] ▶︎ started claude
        [09:00:01] 🔧 file_search App
        [09:00:02] 🔧 file_read App/Shop.swift
        [09:00:03] 🔧 file_read App/Door.swift
        [09:00:04] 🔧 file_read App/Shop.swift
        [09:00:05] 🔧 file_edit App/Shop.swift
        [09:00:06] 🔧 mcp__studio__file_edit App/Shop.swift
        [09:00:07] 🔧 file_write Tests/ShopTests.swift
        [09:00:08] 💬 The door opens now.
        [09:00:09] 🔧 apple_test ios-sim
        [09:00:10] 🛠 ▶︎ Xcode test ios-sim started
        [09:00:20] 🛠 Xcode test ios-sim: signing, 50 compiled, 0 min
        [09:00:30] 🛠 Xcode test ios-sim finished: testing, 50 compiled, 184 passed, 2 failed, 0 min
        [09:00:31] 🔧 ui_tap Open
        [09:00:32] 🔧 ui_tap Close
        [09:00:33] 🔧 StructuredOutput
        [09:00:34] ✅ finished
        no time stands here
        """
        XCTAssertEqual(texts(log), ["started claude", "reads 2 files: Shop.swift, Door.swift", "changes Shop.swift", "writes ShopTests.swift", "The door opens now.",
                                    "tests the app in the Simulator: 184 tests passed, 2 failed", "tries the app by hand", "has finished"])
        let all = Track.merged(Track.events(log, written: 1_800_000_000))
        XCTAssertEqual(all.map(\.count), [1, 4, 2, 1, 1, 1, 2, 1])
        XCTAssertEqual(all[5].passed, 184)
    }

    func testABuildThatFailsSaysWhy() {
        let all = Track.merged(Track.events("""
        [09:00:00] 🛠 ▶︎ Xcode test macos started
        [09:00:01] 🛠 ⚠︎ /opt/apps/shop/App/Door.swift:23:111: error: 'wheel' is unavailable in macOS
        [09:00:01] 🛠 ⚠︎ |                    `- error: 'wheel' is unavailable in macOS
        [09:00:02] 🛠 Xcode test macos failed (exit 65): compiling, 16 compiled, 0 min
        [09:00:03] 📚 indexed 4 new or changed files
        [09:00:03] 📌 build left 3 note(s) on the board
        [09:00:04] 🛠 Xcode test macos finished: testing, 4 passed, 0 min
        """, written: 1_800_000_000))
        XCTAssertEqual(all.map(\.text), ["Door.swift:23: 'wheel' is unavailable in macOS", "tests the app on this Mac, 16 files compiled: does not pass", "tests the app on this Mac: 4 tests passed"], "no home folder, and the good run does not hide the bad one")
        XCTAssertEqual(Track.event("🛠 Xcode test macos failed (exit 65): compiling, 16 compiled, 0 min", 1, 0)?.text, "tests the app on this Mac, 16 files compiled: does not pass")
        XCTAssertEqual(["finished: 4 passed", "finished: 4 passed, 1 failed", "failed (exit 65): compiling", ": signing"].map { Track.event("🛠 Xcode test macos \($0)", 1, 0)?.ok }, [true, false, false, nil])
    }

    func testAFailedTestIsOneLine() {
        let all = Track.merged(Track.events("""
        [09:00:01] 🛠 ⚠︎ /opt/apps/shop/Tests/DoorTests.swift:64: error: -[AppTests.DoorTests testTheDoorOpens] : XCTAssertTrue failed - it is stuck
        [09:00:01] 🛠 ✗ Test Case '-[AppTests.DoorTests testTheDoorOpens]' failed (0.078 seconds).
        [09:00:02] 🛠 ✗ Test Case '-[AppTests.DoorTests testTheBellRings]' failed (0.078 seconds).
        """, written: 1_800_000_000))
        XCTAssertEqual(all.map(\.text), ["“the door opens” fails: XCTAssertTrue failed - it is stuck", "“the bell rings” fails"])
    }

    func testRunsSideBySideStayApart() {
        let all = Track.merged(Track.events("""
        [09:00:00] 🛠 ▶︎ Xcode test macos started
        [09:00:00] 🛠 ▶︎ Xcode test ios-device started
        [09:00:01] 🛠 Xcode test macos: testing, 2 passed
        [09:00:01] 🛠 Xcode test ios-device: testing, 1 passed
        [09:00:02] 🛠 Xcode test ios-device finished: testing, 3 passed, 0 min
        [09:00:03] 🛠 Xcode test macos finished: testing, 5 passed, 0 min
        """, written: 1_800_000_000))
        XCTAssertEqual(all.map(\.passed), [3, 5])
        XCTAssertEqual(Set(all.map(\.run)).count, 2)
    }

    /// 185 on the Mac and 154 of them on a device: 185 pass. A change makes the older run say nothing.
    func testTheLargestRunOnThisCodeCounts() {
        let run = { (at: Int, place: String, n: Int) in "[09:00:0\(at)] 🛠 Xcode test \(place) finished: testing, \(n) passed, 0 min" }, edit = "[09:00:05] 🔧 file_edit App/Shop.swift"
        let passed = { (log: [String]) in Track.passing(Track.events(log.joined(separator: "\n"), written: 1_800_000_000)) }
        XCTAssertEqual(passed([run(1, "macos", 185), run(2, "ios-device", 154)]), 185)
        XCTAssertEqual(passed([run(1, "macos", 185), edit, run(6, "ios-device", 154)]), 154)
        XCTAssertEqual(passed([run(1, "macos", 185), edit]), 185, "until the next run, the last one is what is known")
        XCTAssertNil(passed([edit]))
    }

    // The log knows only the time of day: a run over midnight, and the seconds between two writers.
    func testTheDaysAreCountedBackFromTheLastLine() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let written = 1_800_000_000.0, day = utc.startOfDay(for: Date(timeIntervalSince1970: written)).timeIntervalSince1970          // 08:00:00
        let ts = Track.events("[23:59:58] 💬 a\n[00:00:03] 💬 b\n[00:00:02] 💬 c\n[07:59:00] 💬 d", written: written, calendar: utc).map { $0.ts - day }
        XCTAssertEqual(ts, [-2, 3, 2, 28_740])
        XCTAssertEqual(Track.events("", written: written).count, 0)
    }

    /// Built on Monday, answered on Thursday at a later hour: the clock alone knows nothing of the days between.
    func testTheDaysAreThoseOfTheSteps() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let monday = utc.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).timeIntervalSince1970, thursday = monday + 3 * 86_400
        let steps = [monday + 9 * 3600...monday + 9.5 * 3600, thursday + 10 * 3600...thursday + 10.2 * 3600]
        let ts = Track.events("[09:00:10] 💬 a\n[09:20:00] 💬 b\n[10:05:00] 💬 c\n[10:40:00] 💬 the owner says yes", written: thursday + 10 * 3600 + 2400, steps: steps, calendar: utc).map(\.ts)
        XCTAssertEqual(ts, [monday + 32_410, monday + 33_600, thursday + 36_300, thursday + 38_400])
    }
    func testWhatOtherAgentsWrite() {
        let all = Track.events("""
        [09:00:01] 💭 I think that the door is stuck
        [09:00:02] ✏️ App/Shop.swift, App/Door.swift
        [09:00:03] 🔧 $ /bin/zsh -lc "ls App"
        [09:00:04] 🔎 door hinges
        [09:00:05] 🔎 audit: AC3 can only be confirmed by a person
        """, written: 1_800_000_000)
        XCTAssertEqual(all.map(\.text), ["changes Shop.swift", "changes Door.swift", "runs ls App", "looks something up door hinges", "criterion 3 can only be confirmed by a person"])
        XCTAssertEqual(all.map(\.kind), [.change, .change, .look, .read, .review])
        XCTAssertEqual(all.map(\.file).prefix(2), ["App/Shop.swift", "App/Door.swift"])
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "two files of one line are two rows of the list")
    }

    func testThePiecesOfADiff() {
        XCTAssertEqual(Track.hunks("diff --git a/My App/A.swift b/My App/A.swift\n--- a/My App/A.swift\t\n+++ b/My App/A.swift\t\n@@ -1 +1 @@\n+x\n").keys.sorted(), ["My App/A.swift"], "git ends such a path with a tab")
        let h = Track.hunks("diff --git a/A.swift b/A.swift\n--- a/A.swift\n+++ b/A.swift\n@@ -1,2 +1,2 @@\n x\n-old\n+new\n@@ -9 +9 @@\n+++ b/no file\ndiff --git a/B b/B\nBinary files differ\n")
        XCTAssertEqual(h.keys.sorted(), ["A.swift"])
        XCTAssertEqual(h["A.swift"]!.map { $0.map { "\($0.mark)\($0.text)" } }, [[" x", "-old", "+new"], ["+++ b/no file"]], "a line that begins with ++ is code")
    }

    private func item() throws -> (id: Int, start: Double) {
        let dir = p["workdir"].s, start = Double(Int(Date().timeIntervalSince1970) - 1000)
        let git = { (a: [String]) in Sh.run(["git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com"] + a, timeout: 30).out.trimmed }
        let id = try Projects.enqueue(slug, "feature", "A shop with a door", payload: ["acceptance": ["The door opens", "The shop closes at night"]])
        let base = git(["rev-parse", "HEAD"])
        try Files.write(Files.join(dir, "Shop.swift"), "let door = 1\nlet night = 2\n")
        _ = git(["add", "."]); _ = git(["commit", "-qm", "feat: the door", "--date=@\(Int(start) + 100)"])
        let tip = git(["rev-parse", "HEAD"])
        _ = try DB.x("INSERT OR REPLACE INTO wf(work_id, state) VALUES(?, ?)", id, (["base": J(base), "tip": J(tip), "candidate_sha": J(tip)] as JSON).dump())
        for (node, from, to) in [("build", 0.0, 100.0), ("verify", 100, 200), ("qa", 5000, 5100)] {
            let s = Spans.open("step", node, work: id, project: slug, started: start - 5000 + from)
            Spans.close(s, ok: true, ended: start - 5000 + to)
        }
        return (id, start - 5000)
    }

    func testTheWorkAtEachMoment() throws {
        let (id, start) = try item(), plan = try Track.plan(id)
        XCTAssertFalse(plan.live)
        XCTAssertEqual(plan.shifts.count, 2, "the hour in which nobody worked is no part of it")
        XCTAssertEqual([plan.moment(0), plan.moment(0.5), plan.moment(1)], [start, start + 150, start + 5100])
        XCTAssertEqual(plan.share(start + 3000), 2 / 3, accuracy: 0.001)
        XCTAssertEqual(plan.pieces.map(\.node), ["build", "verify", "qa"])
        XCTAssertEqual(plan.at(start + 50).crew, "Engineer")
        XCTAssertEqual(plan.at(start + 150).crew, "Test bench")
        XCTAssertEqual(plan.at(start + 5050).crew, "Independent reviewer")
        XCTAssertEqual(plan.at(start + 50).goals.map(\.state), [.open, .open])
        XCTAssertEqual(plan.at(start + 50).files.count, 0, "nothing was committed by then")
        let end = plan.at(.infinity)
        XCTAssertEqual(end.goals.map(\.text), ["The door opens", "The shop closes at night"])
        XCTAssertFalse(end.goals.contains { $0.state == .proven }, "nothing has a proof")
        XCTAssertEqual(end.minutes, 5, accuracy: 0.01)
    }

    func testTheCodeOfTheLastChange() throws {
        let (id, _) = try item(), end = try Track.plan(id).at(.infinity)
        XCTAssertEqual(end.files.map(\.name), ["Shop.swift"])
        XCTAssertEqual(end.files.first?.added, 2)
        XCTAssertEqual(end.code.map(\.text), ["let door = 1", "let night = 2"])
        XCTAssertEqual(end.codeFile, "Shop.swift")
    }

    func testTheNameOfATestIsASentence() {
        XCTAssertEqual(Track.sentence("testArmedSystemHoldsOnlyTheStoresOwnAlarms"), "armed system holds only the stores own alarms")
        XCTAssertEqual(Track.sentence("testTheURLWithHTTPSIs_kept"), "the URL with HTTPS is kept")
        XCTAssertEqual(Track.sentence("test"), "test")
        XCTAssertEqual(Track.why("184 passed, 1 failed, 10 skipped; testTheDoorOpens(): XCTAssertTrue failed - it is stuck"), "1 test fails: “the door opens”")
        XCTAssertEqual(Track.why("135 passed, 6 failed, 0 skipped; testA(): x; testB(): y"), "6 tests fail, first: “a”")
        XCTAssertEqual(Track.why("0 passed, 0 failed, 0 skipped | /opt/apps/shop/App/Door.swift:23:111: error: 'wheel' is unavailable in macOS | Testing failed"), "Door.swift:23: 'wheel' is unavailable in macOS")
        XCTAssertEqual(Track.why("0 passed, 0 failed, 0 skipped | hung"), "hung")
        XCTAssertEqual(Track.plain("testTheDoorOpensWide() and testTheDoorOpens fail in Tests/testTheDoorOpens.swift; test it"), "“the door opens wide” and “the door opens” fail in Tests/testTheDoorOpens.swift; test it")
        XCTAssertEqual(Track.why("AC1 failed on the iPad, AC10 did not"), "criterion 1 failed on the iPad, criterion 10 did not")
    }
    func testWhyAReportSendsTheWorkBack() {
        let audit = { (open: [String]) -> JSON in ["items": JSON.parse("[" + ["AC1", "AC2", "AC3"].map { "{\"id\":\"\($0)\",\"proven\":\(!open.contains($0)),\"reason\":\"no test for \($0)\"}" }.joined(separator: ",") + "]") ?? []] }
        XCTAssertEqual(Track.why("audit", audit(["AC1", "AC3"]), "s"), "2 of 3 criteria have no proof yet")
        XCTAssertEqual(Track.why("audit", audit(["AC2"]), "s"), "1 of 3 criteria has no proof yet: no test for criterion 2")
        let qa: JSON = ["findings": [["kind": "proof-gap", "severity": "P1", "title": "no device"], ["kind": "defect", "severity": "P2", "title": "The door squeaks"], ["kind": "defect", "severity": "P1", "title": "AC2: the door is stuck"]]]
        XCTAssertEqual(Track.why("qa", qa, "s"), "criterion 2: the door is stuck, and 1 more")
        XCTAssertEqual(Track.why("qa", [:], "It does not start."), "It does not start.")
    }

    /// Build, tests that fail, a repair, tests that pass, a review, and a proof check that has to wait for the device.
    private func rounds() throws -> (Track.Plan, Double) {
        let id = try Projects.enqueue(slug, "feature", "The door is stuck", payload: ["acceptance": ["The door opens"]]), t = Double(Int(Date().timeIntervalSince1970) - 1000)
        let report: JSON = ["findings": [["kind": "defect", "severity": "P1", "title": "The bell is silent"]]]
        for (node, from, to, told) in [("build", 0.0, 100.0, "I oiled the door."), ("verify", 100, 120, ""), ("debug", 120, 200, "I changed the hinge."), ("verify", 200, 210, ""), ("qa", 210, 240, "Sound."),
                                       ("debug", 240, 300, "The bell rings."), ("verify", 300, 310, ""), ("qa", 310, 320, "Fine."), ("acceptance_gate", 320, 320, ""), ("device", 320, 380, ""), ("acceptance_gate", 380, 380, "")] {
            Spans.close(Spans.open("step", node, work: id, project: slug, started: t + from), ok: true, ended: t + to)
            _ = try DB.x("INSERT INTO steps(work_id, project, node, state, started, ended, summary, result) VALUES(?,?,?,'done',?,?,?,?)", id, slug, node, t + from, t + to, told, node == "qa" && from < 300 ? report.dump() : "{}")
        }
        for (at, kind, target, result, told) in [(110.0, "mac", "macOS", "fail", "8 passed, 1 failed, 0 skipped; testTheDoorOpens(): stuck"), (205, "mac", "macOS", "pass", "9 passed, 0 failed, 0 skipped"),
                                                 (208, "simulator", "Simulator", "pass", "12 passed, 0 failed, 0 skipped"), (309, "mac", "macOS", "pass", "10 passed, 0 failed, 0 skipped"), (370, "real-device", "iPad", "pass", "11 passed, 0 failed, 0 skipped")] {
            _ = try DB.x("INSERT INTO evidence(ts, project, work_id, kind, check_name, target, result, summary) VALUES(?,?,?,?,'test',?,?,?)", t + at, slug, id, kind, target, result, told)
        }
        return (try Track.plan(id), t)
    }
    func testEachRoundGoesAsFarAsItHolds() throws {
        let (plan, _) = try rounds(), all = plan.at(.infinity).rounds
        XCTAssertEqual(all.map { $0.cells.map(\.station) }, [[.build, .test], [.build, .test, .review], [.build, .test, .review, .device, .proof]], "the proof that waited for the device comes after it")
        XCTAssertEqual(all.map { $0.cells.map(\.state) }, [[.good, .bad], [.good, .good, .bad], [.good, .good, .good, .good, .waits]])
        XCTAssertEqual(all.map(\.cause), ["", "1 test fails: “the door opens”", "The bell is silent"])
        XCTAssertEqual(all.map(\.from), [nil, .test, .review])
        XCTAssertEqual(all.map { $0[.build]?.told }, ["I oiled the door.", "I changed the hinge.", "The bell rings."])
        XCTAssertEqual(all.map { $0[.test]?.passed }, [8, 12, 10], "of several places the largest run, unless one fails")
        XCTAssertEqual(all.map { $0[.test]?.total }, [9, 12, 12])
        XCTAssertEqual(all[1][.test]?.runs.count, 2)
        XCTAssertEqual(all[2][.device]?.passed, 11)
        XCTAssertEqual(all[2][.proof]?.goals, [false])
        XCTAssertEqual(plan.stations, [.build, .test, .review, .device, .proof])
    }
    func testRedBeforeAnybodyRepairs() throws {
        let id = try Projects.enqueue(slug, "feature", "Stuck"), t = Double(Int(Date().timeIntervalSince1970) - 1000)
        for (node, from, to) in [("build", 0.0, 100.0), ("verify", 100, 120)] { Spans.close(Spans.open("step", node, work: id, project: slug, started: t + from), ok: true, ended: t + to) }
        _ = try DB.x("INSERT INTO evidence(ts, project, work_id, kind, check_name, target, result, summary) VALUES(?,?,?,'mac','test','macOS','fail','8 passed, 1 failed, 0 skipped; testTheDoorOpens(): stuck')", t + 110, slug, id)
        XCTAssertEqual(try Track.plan(id).at(.infinity).rounds.map { $0.cells.map(\.state) }, [[.good, .bad]])
    }
    /// The app ran on the device and found by itself that something is wrong.
    func testAProbeThatFailsOnTheDevice() throws {
        let (plan, t) = try rounds()
        _ = try DB.x("INSERT INTO evidence(ts, project, work_id, kind, check_name, target, result, summary) VALUES(?,?,?,'runtime','AC1','iPad','fail','AC1 failed on the iPad: the door is stuck')", t + 375, slug, plan.work)
        let device = try XCTUnwrap(try Track.plan(plan.work).at(.infinity).rounds.last?[.device])
        XCTAssertEqual([device.passed, device.failed], [11, 1])
        XCTAssertEqual(device.why, "criterion 1 failed on the iPad: the door is stuck")
    }
    func testATimeLapseKnowsNoFuture() throws {
        let (plan, t) = try rounds(), early = plan.at(t + 105).rounds, mid = plan.at(t + 150).rounds
        XCTAssertEqual(early.map { $0.cells.map(\.state) }, [[.good, .works]])
        XCTAssertNil(early[0][.test]?.passed, "the run has not ended")
        XCTAssertEqual(mid.count, 2)
        XCTAssertEqual(mid[1][.build]?.state, .works)
        XCTAssertEqual(mid[1][.build]?.told, "", "the repair is not reported yet")
        XCTAssertEqual(mid[1].cause, "1 test fails: “the door opens”")
        XCTAssertEqual(plan.at(t - 5).rounds, [])
        XCTAssertEqual(plan.at(t + 105).goals.map(\.state), [.open])
    }

    /// A goal says what showed it, not what was needed: the owner's word can stand in for a device, and for a test that could not see it.
    func testAGoalNamesOnlyWhatShowedIt() {
        let tests = "#4 command tests: 5 passed, 0 failed, 0 skipped", you = "owner #5 owner-observed AC3 on owner: owner confirms: It is easy to read"
        XCTAssertEqual(Track.by(["automated": tests + "; QA: read it"]), "shown by 5 tests")
        XCTAssertEqual(Track.by(["automated": tests, "real-device": you, "owner": you]), "shown by 5 tests and you")
        XCTAssertEqual(Track.by(["automated": tests, "real-device": "device run #6 real-device launch on iPhone: stayed up", "owner": you]), "shown by 5 tests, a real device and you")
        XCTAssertEqual(Track.by(["automated": "owner confirms #5 owner-observed AC1 on owner: works; checks: " + tests]), "shown by you")
        XCTAssertEqual(Track.by(["automated": "#4 mac test on macOS: 1 passed, 0 failed", "real-device": "probe #7 runtime AC1 on iPad: ok"]), "shown by 1 test and a real device")
        XCTAssertEqual(Track.by(["automated": "#4 mac build on macOS: built"]), "shown by tests"); XCTAssertEqual(Track.by([:]), "")
    }

    /// A long step that writes nothing is work, and a night in which a cut-off step stood open is not.
    func testASilentStepIsWork() throws {
        let id = try Projects.enqueue(slug, "feature", "Quiet"), t = Double(Int(Date().timeIntervalSince1970)) - 90_000
        for (node, from, to) in [("build", 0.0, 2400.0), ("verify", 2400, 2460), ("qa", 2460, 60_000)] { Spans.close(Spans.open("step", node, work: id, project: slug, started: t + from), ok: true, ended: t + to) }
        let plan = try Track.plan(id)
        XCTAssertEqual(plan.shifts.first, t...t + 2460)
        XCTAssertEqual(plan.shifts.count, 2)
        XCTAssertEqual(plan.pieces.first?.node, "build")
    }

    /// Without a scheduler nobody works, whatever the row says. With one, new files count before they are committed.
    func testOnlyARunningStudioIsLive() throws {
        let (id, _) = try item()
        _ = try DB.x("UPDATE work SET state='running' WHERE id=?", id)
        XCTAssertFalse(try Track.plan(id).live)
        let before = Track.mark(id), fd = open(Scheduler.lockPath(), O_RDWR | O_CREAT, 0o600)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertNotEqual(Track.mark(id), before, "the page notices it")
        try Files.write(Files.join(p["workdir"].s, "New.swift"), "let a = 1\nlet b = 2\n")
        let now = try Track.plan(id).at(.infinity)
        XCTAssertTrue(now.live)
        XCTAssertEqual(now.files.first { $0.name == "New.swift" }?.added, 2)
    }
    func testAnApprovalWaitsForTheOwner() throws {
        let (plan, _) = try rounds()
        _ = try DB.x("UPDATE work SET state='waiting_approval' WHERE id=?", plan.work)
        let waits = try Track.plan(plan.work)
        XCTAssertTrue(waits.needsApproval)
        XCTAssertEqual(waits.at(.infinity).rounds.last?.cells.last?.state, .waits)
    }

    func testTheItemToWatch() throws {
        XCTAssertNil(try Track.work(slug), "nothing has run")
        let (id, _) = try item()
        _ = try DB.x("INSERT INTO steps(work_id, project, node, state, started) VALUES(?, ?, 'build', 'done', 1)", id, slug)
        XCTAssertEqual(try Track.work(slug), id)
        let before = Track.mark(id)
        Activity.append(id, "💬 hello")
        XCTAssertNotEqual(before, Track.mark(id), "there is something new to see")
        XCTAssertThrowsError(try Track.plan(999_999))
    }

    /// The rows of the Platforms panel: what ran, with its count, and a failure in words without the folders of this Mac.
    func testAPlatformSaysWhatEachCheckFound() throws {
        _ = try project("tide")
        try DB.x("UPDATE projects SET platforms=? WHERE slug='tide'", J(["ios", "macos"]).dump())
        func ran(_ kind: String, _ check: String, _ target: String, _ result: String, _ summary: String) throws {
            try DB.x("INSERT INTO evidence(ts,project,kind,check_name,target,device,result,summary) VALUES(?,'tide',?,?,?,'Sample',?,?)", now(), kind, check, target, result, summary)
        }
        try ran("mac", "test", "macOS", "fail", "95 passed, 2 failed, 0 skipped; TideTests.testTheClockRings()")
        try ran("real-device", "build", "iPhone", "fail", "build failed | /Volumes/Work/apps/Tide.xcodeproj: error: the device is not registered")
        let p = try DB.project("tide")!, rows = try AppState.platforms(p), ios = rows.first { $0["family"].s == "ios" }!["steps"].arr
        XCTAssertEqual(ios.map { $0["short"].s }, ["Tests", "Compile", "Build for iPhone", "Run on iPhone"])
        XCTAssertEqual([ios[0]["passed"], ios[0]["failed"]], [95, 2])
        XCTAssertEqual(ios[0]["why"].s, "2 tests fail, first: “the clock rings”")
        XCTAssertEqual(ios[2]["why"].s, "build failed: Tide.xcodeproj: error: the device is not registered")
        XCTAssertEqual(ios[3]["result"], "none")
        XCTAssertTrue(ios.allSatisfy { !$0["icon"].s.isEmpty })
        try ran("mac", "test", "macOS", "pass", "97 passed, 0 failed, 0 skipped")
        let mac = try AppState.platforms(p).first { $0["family"].s == "macos" }!["steps"].arr
        XCTAssertEqual(mac.map { $0["short"].s }, ["Build", "Tests", "Launch"])
        XCTAssertTrue(mac[0]["passed"].isNull, "a passed test run built it, but a build has no tests")
        XCTAssertEqual(mac[1]["passed"], 97)
    }

    func testAReasonThatWasCutEndsWithAWord() {
        XCTAssertEqual(Track.failure("it failed"), "it failed")
        let long = Track.failure(String(repeating: "the device must be registered ", count: 12))
        XCTAssertTrue(long.hasSuffix("…"), long); XCTAssertFalse(long.hasSuffix(" …"), long); XCTAssertLessThan(long.count, 222)
        XCTAssertEqual(Track.failure("a ------------ b\n   c"), "a b c")
    }
}
