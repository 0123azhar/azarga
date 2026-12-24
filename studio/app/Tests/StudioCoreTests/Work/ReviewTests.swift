// What a review gets to read, and what becomes of its findings when the same code is reviewed again.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class ReviewTests: WorkflowBase {
    let lost: JSON = ["severity": "P0", "title": "Deletes all data", "detail": "d", "file": "App/A.swift"]

    func testAReopenedItemIsReviewedByItsDiffToo() {
        let first = Workflow.whatToReview(["base": "abc123"], [])
        XCTAssertTrue(first.contains("git diff abc123..HEAD") && first.contains("read only code it touches")); XCTAssertFalse(first.contains("earlier review"))
        let again = Workflow.whatToReview(["base": "abc123", "tip": "def456", "reopened": true], [lost])               // not what others have added since
        for part in ["git diff abc123..def456`", "reopened", "criteria against the code as it is now", "- P0 Deletes all data (App/A.swift)"] { XCTAssertTrue(again.contains(part), "\(part): \(again)") }
        XCTAssertFalse(again.contains("read only code it touches"))
        XCTAssertFalse(Workflow.whatToReview(["reopened": true], []).contains("git diff"), "it has no change of its own")
        XCTAssertTrue(Workflow.recheckPrompt(["findings": [], "doubts": [lost]], since: "abc123", acc: []).contains("- P0 Deletes all data"))
    }

    /// What is still open has to come back as what it was: a minor defect that explains the report blocks only by that mark.
    func testARecheckHearsWhatEachFindingWas() {
        let minor: JSON = ["severity": "P2", "title": "Old alarm stays", "file": "A.swift", "kind": "defect", "explains_report": true]
        let gap: JSON = ["severity": "P1", "title": "Not seen on a phone", "file": "", "kind": "proof-gap"]
        let text = Workflow.recheckPrompt(["findings": [minor, gap]], since: "abc123", acc: [])
        XCTAssertTrue(text.contains("- P2 Old alarm stays (A.swift) [defect, explains_report]") && text.contains("- P1 Not seen on a phone [proof-gap]"), text)
        XCTAssertTrue(text.contains("proof-gap when the repair looks right and only a device or the owner can confirm it"), text)
        let many = Workflow.recheckPrompt(["findings": .array((1...12).map { ["severity": "P1", "title": J("Finding \($0).")] })], since: "abc123", acc: [])
        XCTAssertTrue(many.contains("Finding 12."), "it answers for each of them")
    }

    /// The re-check fails the change, but its report names only one of two earlier findings, as fixed. That is no pass.
    func testAFailedRecheckPassesOnlyWhenEveryEarlierFindingIsGone() throws {
        func gone(_ t: String) -> JSON { ["severity": "P1", "title": J(t), "detail": "d", "file": "App/A.swift", "kind": "fixed"] }
        for (fixed, passes) in [([gone("Deletes all data")], false), ([gone("Deletes all data"), gone("Never rings")], true)] {
            let data: JSON = ["qa": ["verdict": "fail", "findings": .array(fixed)], "debug": ["files_changed": [], "fix_summary": ""]]
            try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
            let w = try Projects.enqueue(slug, "feature", "Night mode \(passes)")
            var st = try Workflow.run(w)
            st["debug_round"] = 1                                 // after a repair: a new review, not the answer of the last one
            st["qa"]["passed"] = false
            st["qa"]["findings"] = [lost, ["severity": "P1", "title": "Never rings", "detail": "d", "file": "App/A.swift"]]
            try Files.write(Files.join(p["workdir"].s, "App/A\(passes).swift"), "// repaired\n")
            _ = try Git.commit(p["workdir"].s, "fix: both", trailers: [])
            st["candidate_sha"] = J(Git.head(p["workdir"].s))
            try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
            try Workflow.save(w, "qa", st)
            let out = try? Workflow.run(w)
            XCTAssertEqual(out?["qa"]["passed"].truthy ?? false, passes, Activity.tail(w))
        }
    }

    func testAnEarlierFindingThatAFailedReviewLeavesOutIsStillOpen() {
        func f(_ title: String, _ kind: String = "defect") -> JSON { ["severity": "P1", "title": J(title), "kind": J(kind)] }
        let long = String(repeating: "The snooze button hides the time ", count: 8), was = [f(long), f("Never rings")]
        func open(_ now: [JSON]) -> [String] { Workflow.unanswered(now, was).map { $0["title"].s } }
        XCTAssertEqual(open([f(long.cut(160), "fixed")]), ["Never rings"], "it copies the title as far as it was shown")
        XCTAssertEqual(open([f("never  RINGS", "proof-gap")]), [long], "an answer that only a device can confirm is one, too")
        XCTAssertEqual(open([f(long.cut(160), "fixed"), f("Never rings")]), [])
        XCTAssertEqual(open([f("Snooze is gone", "fixed"), f("The ringing is back", "fixed")]), [], "two answers in other words")
        XCTAssertEqual(open([f("Something new")]), []); XCTAssertEqual(open([]), [])
        XCTAssertEqual(Workflow.unanswered([f("x", "fixed")], []), [])
    }

    static let twice = "A script draws every icon file, and running it again gives the same images.", rings = "A system alarm rings at the set time on an iPhone"
    private func check(_ c: String, _ passed: Bool, _ method: String = "artifact", _ evidence: String = "e") -> JSON {
        ["criterion": J(c), "method": J(method), "passed": .bool(passed), "evidence": J(evidence)]
    }

    /// Pilot app #30: "I did not run the script twice", "I did not open the Home Screen", and the owner was asked to do both.
    func testWhatAReviewLeavesOpenAndCouldSettleItself() {
        let acc = [Self.twice, Self.rings], w: JSON = ["kind": "feature", "title": "An app icon"]
        func open(_ checks: [JSON], _ findings: [JSON] = []) -> [String] { Workflow.undone(["acceptance_checks": .array(checks), "findings": .array(findings)], w, acc).map { $0["id"].s } }
        let no = [check(Self.twice, false), check(Self.rings, false, "simulator")]
        XCTAssertEqual(open(no), ["AC1"], "a real iPhone is not for it")
        XCTAssertEqual(open([check(Self.rings, true, "real-device")]), ["AC1"], "left out altogether")
        XCTAssertEqual(open([check(Self.twice, true), check(Self.rings, false, "simulator")]), [])
        XCTAssertEqual(open([check(Self.twice, false, "owner", "only a person can say")]), [], "it says that it cannot")
        XCTAssertEqual(open(no, [lost]), [], "a repair comes first, and another review after it")
        XCTAssertEqual(open(no, [["title": "Faint", "kind": "defect", "severity": "P3"]]), ["AC1"], "nobody repairs anything for this one")
        XCTAssertEqual(open(no, [["title": "No proof", "kind": "proof-gap"], ["title": "Old", "kind": "fixed"], ["title": "Else", "kind": "defect", "scope": "out-of-scope"]]), ["AC1"])
        let text = Workflow.finishPrompt(Workflow.undone(["acceptance_checks": .array(no)], w, acc), ["summary": "Looks right."])
        for part in ["Looks right.", "- AC1: \(Self.twice) [you wrote: e]", "give it the method real-device or owner"] { XCTAssertTrue(text.contains(part), text) }

        let first: JSON = ["verdict": "fail", "acceptance_checks": .array(no), "look": [["mark": "craft"]],
                           "findings": [["title": "No proof", "kind": "proof-gap"], ["title": "Old", "kind": "fixed"]]]
        let second: JSON = ["verdict": "pass", "acceptance_checks": [check(Self.twice, true, "automated", "same sums"), check(Self.rings, true, "simulator", "looks fine")], "findings": [], "look": []]
        let all = Workflow.finished(first, second, Workflow.undone(first, w, acc), acc)
        XCTAssertEqual(all["acceptance_checks"].arr.map { $0["evidence"].s }, ["same sums", "e"], "only what was open gets a new answer")
        XCTAssertEqual(all["verdict"].s, "pass"); XCTAssertEqual(all["look"].arr.count, 1)
        XCTAssertFalse(text.contains("fixed when nothing of it is open any more"), "there was no finding to answer")
        XCTAssertTrue(Workflow.finishPrompt([], first).contains("fixed when nothing of it is open any more, otherwise proof-gap with what is still missing.\n-  No proof [proof-gap]\n"), Workflow.finishPrompt([], first))

        // A finding without an answer stands: without "needs a real iPhone" the start of the app counted as the proof that an alarm rings.
        XCTAssertEqual(all["findings"].arr.map { $0["title"].s }, ["No proof", "Old"])
        var answered = second
        answered["findings"] = [["title": "No proof", "kind": "fixed"], ["title": "Crash", "kind": "defect"]]
        let settled = Workflow.finished(first, answered, Workflow.undone(first, w, acc), acc)["findings"].arr
        XCTAssertEqual(settled.map { "\($0["title"].s) \($0["kind"].s)" }, ["No proof fixed", "Crash defect", "Old fixed"])
    }

    /// The second turn looks at one thing and sees another one fail: that is newer than the first look.
    func testWhatTheSecondTurnSeesFailIsNoLongerPassed() {
        let shows = "The list shows two alarms by time", acc = [Self.twice, shows], w: JSON = ["kind": "feature", "title": "An app icon"]
        let first: JSON = ["acceptance_checks": [check(Self.twice, false), check(shows, true, "simulator", "seen")]]
        func after(_ now: JSON) -> JSON { Workflow.finished(first, ["acceptance_checks": [check(Self.twice, true), now]], Workflow.undone(first, w, acc), acc)["acceptance_checks"].arr[1] }
        XCTAssertEqual(after(check(shows, false, "simulator", "one is missing")), check(shows, false, "simulator", "one is missing"))
        for now in [check(shows, false, "simulator", ""), check(shows, false, "owner", "not looked at again"), check(shows, true, "simulator", "again")] {
            XCTAssertEqual(after(now)["evidence"].s, "seen", now.dump())
        }
    }

    /// The first review is paid for and complete: it must not wait for a second turn that cannot come.
    func testWithoutItsSecondTurnAReviewStillCounts() throws {
        let id = try Projects.enqueue(slug, "feature", "An app icon", payload: ["acceptance": [J(Self.twice)]]), w = try XCTUnwrap(DB.work(id))
        let first: JSON = ["verdict": "fail", "acceptance_checks": [check(Self.twice, false)], "findings": []], r: JSON = ["id": 7, "from": ["provider": "claude", "specialist": "qa", "id": "sim-1"]]
        try OwnerEdits.begin(p, work: id)
        for (n, why) in [StudioError.blocked("qa token budget: stopped"), .runtime("agent task 'qa' failed twice"), .waitForQuota(until: now() + 60, reason: "limit"), .paused].enumerated() {
            var session: JSON?
            let turn = { () throws -> (JSON, JSON) in
                try Workflow.finish(first, r, w, self.p, [Self.twice]) { _, s in
                    session = s
                    throw why
                }
            }
            if n < 2 {
                let (answer, route) = try turn()
                XCTAssertEqual(answer, first); XCTAssertEqual(route, r)
                XCTAssertTrue(Activity.tail(id).contains("its first report counts"), Activity.tail(id))
            } else { XCTAssertThrowsError(try turn(), "\(why): this ends by itself") }
            XCTAssertEqual(session?["id"].s, "sim-1", "a review from before a restart goes on, too")
        }
    }

    func testAReviewGoesOnUntilItsOwnChecksAreDone() throws {
        for settles in [true, false] {
            func answer(_ done: Bool) throws {
                let data: JSON = ["qa": ["verdict": done ? "pass" : "fail", "findings": done ? [] : [["severity": "P3", "title": "No proof", "detail": "d", "file": "", "kind": "proof-gap"]],
                                         "acceptance_checks": [check(Self.twice, done)]]]
                try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.6, "data": data], "codex": ["used_pct": 30, "delay_s": 0.6, "data": data]])
            }
            try answer(false)
            let w = try Projects.enqueue(slug, "feature", "An app icon \(settles)", payload: ["acceptance": [J(Self.twice)]])
            let next = Thread { [settles] in
                for _ in 0..<600 where !Thread.current.isCancelled {
                    if (try? DB.one("SELECT 1 FROM steps WHERE work_id=? AND key='qa:0' AND state='running'", w)) ?? nil != nil { usleep(200_000); try? answer(settles); return }
                    usleep(30_000)
                }
            }
            next.start()
            _ = try? Workflow.run(w)
            let rows = try DB.q("SELECT key, session_id FROM steps WHERE work_id=? AND node='qa' ORDER BY id", w)
            XCTAssertEqual(rows.map { $0["key"].s }, ["qa:0", "qa:0+"], "once, and no more"); XCTAssertEqual(Set(rows.map { $0["session_id"].s }).count, 1, "it knows the code already")
            let st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))
            XCTAssertEqual(st["verification"]["status"].s, settles ? "passed" : "human-needed", st["blocked"].s)
            XCTAssertTrue(Activity.tail(w).contains("QA left AC1 open"), Activity.tail(w))
        }
    }

    /// The first turn adds a test, the second one is changing it when its agent fails for good. And the first one had no answer to an earlier finding.
    func testAFailedSecondTurnLeavesTheTestsOfTheFirst() throws {
        let file = Files.join(p["workdir"].s, "Tests/IconTests.swift"), other = Files.join(p["workdir"].s, "Tests/HalfTests.swift")
        let data: JSON = ["qa": ["verdict": "fail", "findings": [["severity": "P3", "title": "No proof", "detail": "d", "file": "", "kind": "proof-gap"]], "acceptance_checks": [check(Self.twice, false)]]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.6, "data": data], "codex": ["used_pct": 30, "delay_s": 0.6, "data": data]])
        let w = try Projects.enqueue(slug, "feature", "An app icon", payload: ["acceptance": [J(Self.twice)]])
        let agent = Thread {
            func running(_ key: String) -> Bool { (try? DB.one("SELECT 1 FROM steps WHERE work_id=? AND key=? AND state='running'", w, key)) ?? nil != nil }
            func wait(_ key: String) { for _ in 0..<900 where !running(key) { usleep(30_000) } }
            wait("qa:0"); usleep(100_000)
            try? Files.write(file, "a test")
            try? DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.6, "fail_times": 9], "codex": ["used_pct": 30, "delay_s": 0.6, "fail_times": 9]])
            wait("qa:0+")
            try? Files.write(file, "a test, and half a te"); try? Files.write(other, "half a te")
        }
        agent.start()
        assertBlocked(w)
        XCTAssertTrue(Activity.tail(w).contains("QA could not go on"), Activity.tail(w))
        XCTAssertEqual(Files.read(file), "a test"); XCTAssertFalse(Files.exists(other))
        XCTAssertEqual(Git.run(p["workdir"].s, "show", "HEAD:Tests/IconTests.swift").trimmed, "a test")
        XCTAssertEqual(try DB.q("SELECT DISTINCT state FROM steps WHERE work_id=? AND key='qa:0+'", w).map { $0["state"].s }, ["failed"])
    }

    func testAFindingWithoutAnAnswerStaysOpenAfterTheSecondTurn() throws {
        let w = try Projects.enqueue(slug, "feature", "An app icon", payload: ["acceptance": [J(Self.twice)]])
        _ = try? Workflow.run(w)
        var st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))
        st["qa"] = ["passed": false, "commit": "", "head": "", "findings": [], "doubts": [lost, ["severity": "P1", "title": "Too small", "detail": "d", "file": ""]]]
        st["debug_round"] = 1; st["qa_runs"] = .null; st["proof_failure"] = .null
        let fixed: JSON = ["severity": "P1", "title": "Too small", "detail": "larger", "file": "", "kind": "fixed"]
        func say(_ done: Bool) throws {
            let data: JSON = ["qa": ["verdict": done ? "pass" : "fail", "findings": done ? [] : [fixed], "acceptance_checks": [check(Self.twice, done)]]]
            try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        }
        try say(false)
        var turns = 0
        Providers.simAsked = { _ in turns += 1; try? say(true) }
        defer { Providers.simAsked = nil }
        XCTAssertEqual(try Workflow.qa(&st), "debug"); XCTAssertEqual(turns, 2)
        XCTAssertEqual(st["qa"]["findings"].arr.map { $0["title"].s }, ["Deletes all data"], "neither turn has said what became of it")
    }

    // MARK: minor defects

    /// A feature item in front of its review, and the state it is in.
    private func inReview(_ acc: [String], kind: String = "feature", _ earlier: JSON = [:]) throws -> (Int, JSON) {
        let w = try Projects.enqueue(slug, kind, "A quiet screen \(randomHex(3))", payload: ["acceptance": .array(acc.map { J($0) })])
        try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
        _ = try? Workflow.run(w)
        var st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))
        st["qa"] = earlier
        if !earlier.obj.isEmpty { st["qa"]["commit"] = J(Git.run(p["workdir"].s, "rev-parse", "HEAD~1").trimmed); st["qa"]["head"] = st["qa"]["commit"] }      // a correction since
        st["debug_round"] = 1; st["qa_runs"] = .null; st["proof_failure"] = .null
        return (w, st)
    }
    private func says(_ verdict: String, _ findings: [JSON], _ checks: [JSON]) throws {
        let data: JSON = ["qa": ["verdict": J(verdict), "findings": .array(findings), "acceptance_checks": .array(checks)]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
    }
    private func finding(_ title: String, _ severity: String, _ kind: String = "defect") -> JSON { ["severity": J(severity), "title": J(title), "detail": "d", "file": "A.swift", "kind": J(kind)] }
    private func followUps() throws -> [String] { try DB.kvGet(AppState.followUpKey(slug)).arr.map { $0["title"].s } }

    /// Pilot app #26: "a message closes the open editor and the draft is gone" was a P2 in the change itself, and nobody heard of it again.
    func testAMinorDefectIsRepairedOnceOrKept() throws {
        let closes = finding("Message closes the editor", "P2"), all = [check(Self.twice, true)], old: JSON = ["passed": false, "findings": [finding("Crash", "P1"), closes]]
        var (_, st) = try inReview([Self.twice])
        try says("fail", [closes], all)
        XCTAssertEqual(try Workflow.qa(&st), "debug", "the reviewer fails the change for it")
        XCTAssertEqual(st["verify"]["results"].arr.map { $0["title"].s }, ["Message closes the editor"], "so the repair hears what it is about"); XCTAssertEqual(try followUps(), [])

        (_, st) = try inReview([Self.twice])
        try says("fail", [finding("Crash", "P1"), closes], all)
        XCTAssertEqual(try Workflow.qa(&st), "debug"); XCTAssertEqual(st["qa"]["findings"].arr.map { $0["title"].s }, ["Crash", "Message closes the editor"], "a repair runs anyway")

        (_, st) = try inReview([Self.twice])
        try says("pass", [closes], all)
        XCTAssertEqual(try Workflow.qa(&st), "acceptance_gate"); XCTAssertEqual(try followUps(), ["Follow-up: Message closes the editor"], "it holds nothing up, and it is not forgotten")

        for (verdict, findings, titles) in [("fail", [finding("Crash", "P1", "fixed"), closes], ["Follow-up: Message closes the editor"]), ("fail", [finding("Crash", "P1", "fixed"), finding("Message closes the editor", "P2", "fixed")], [])] {
            try DB.kvSet(AppState.followUpKey(slug), [])
            (_, st) = try inReview([Self.twice], old)
            try says(verdict, findings, all)
            XCTAssertEqual(try Workflow.qa(&st), "acceptance_gate", "one repair is enough for a minor one"); XCTAssertEqual(try followUps(), titles)
        }

        let data: JSON = ["qa": ["verdict": "fail", "findings": [closes], "acceptance_checks": .array(all)], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, "feature", "A screen that its repair cannot change", payload: ["acceptance": [J(Self.twice)]])
        XCTAssertNoThrow(try Workflow.run(w), "nobody is asked about a minor defect")
        XCTAssertEqual(try followUps(), ["Follow-up: Message closes the editor"]); XCTAssertTrue(Activity.tail(w).contains("1 minor defect(s) saved"), Activity.tail(w))
    }

    /// A re-check has to answer for every earlier finding, and what it leaves out stays: a serious one blocks, a minor one becomes follow-up work.
    func testARecheckLosesNoFinding() throws {
        let crash = finding("Crash", "P1"), closes = finding("Message closes the editor", "P2"), faint = finding("Faint ring", "P3"), all = [check(Self.twice, true)]
        func fixed(_ title: String) -> JSON { finding(title, "P1", "fixed") }
        for (verdict, findings, next, open, kept) in [("fail", [fixed("Message closes the editor")], "qa_unresolved", ["Crash"], []),            // says nothing of the serious one
                                                      ("pass", [fixed("Crash")], "acceptance_gate", [], ["Message closes the editor"]),            // nor of the minor one
                                                      ("fail", [crash, fixed("Message closes the editor"), faint], "qa_unresolved", ["Crash"], ["Faint ring"])] // new, and the next one reads only what is newer
            as [(String, [JSON], String, [String], [String])] {
            try DB.kvSet(AppState.followUpKey(slug), [])
            var (_, st) = try inReview([Self.twice], ["passed": false, "findings": [crash, closes]])
            try says(verdict, findings, all)
            XCTAssertEqual(try Workflow.qa(&st), next, J(findings).dump()); XCTAssertEqual(st["qa"]["findings"].arr.map { $0["title"].s }, open)
            XCTAssertEqual(try followUps(), kept.map { "Follow-up: " + $0 }, J(findings).dump())
        }
    }

    /// The second turn settles what was open and says "pass". The first one had failed the change for a minor defect: that is still to be repaired.
    func testAPassOfTheSecondTurnSkipsNoRepair() {
        let first: JSON = ["verdict": "fail", "findings": [finding("Faint ring", "P3")], "acceptance_checks": [check(Self.twice, false)]], w: JSON = ["kind": "feature"]
        let second: JSON = ["verdict": "pass", "findings": [], "acceptance_checks": [check(Self.twice, true)]], undone = Workflow.undone(first, w, [Self.twice])
        XCTAssertEqual(undone.count, 1); XCTAssertEqual(Workflow.finished(first, second, undone, [Self.twice])["verdict"].s, "fail")
        var gap = first
        gap["findings"] = [finding("Not run", "P3", "proof-gap")]
        XCTAssertEqual(Workflow.finished(gap, second, undone, [Self.twice])["verdict"].s, "pass", "that was all it had to say")
    }

    /// A repair that has come to nothing: only the serious finding is the owner's, and edits that nobody has checked are no finished work.
    func testWhatARepairLeavesOfMinorDefects() throws {
        let closes = finding("Message closes the editor", "P2")
        var (w, st) = try inReview([Self.twice], ["passed": false, "findings": [finding("Crash", "P1"), closes]])
        XCTAssertNil(try Workflow.qaUnresolved(&st)); XCTAssertEqual(try followUps(), ["Follow-up: Message closes the editor"])
        XCTAssertEqual(try DB.q("SELECT check_name FROM failures WHERE work_id=?", w).map { $0["check_name"].s }, ["QA P1: Crash"])

        (w, st) = try inReview([Self.twice], ["passed": false, "findings": [closes]])
        try OwnerEdits.begin(p, work: w)
        try OwnerEdits.turn(p, work: w) { try Files.write(Files.join(p["workdir"].s, "App/Half.swift"), "let half = ") }
        XCTAssertNil(try Workflow.qaUnresolved(&st), "it stops"); XCTAssertTrue(st["blocked"].s.hasPrefix("QA findings"), st["blocked"].s)
    }

    /// The owner has corrected both and asks for another try. A full review names only what still holds, so what it leaves out is gone, and so is what was kept.
    func testAFullReviewSettlesWhatItLeavesOut() throws {
        let closes = finding("Message closes the editor", "P2"), faint = finding("Faint ring", "P3")
        for (again, kept) in [([], []), ([faint], ["Faint ring"])] as [([JSON], [String])] {
            var (_, st) = try inReview([Self.twice], ["passed": false, "findings": [finding("Crash", "P1"), closes, faint]])
            XCTAssertNil(try Workflow.qaUnresolved(&st)); XCTAssertEqual(try followUps().count, 2)
            st["qa"]["commit"] = .null                                                              // as `reopen` leaves it
            try says("pass", again, [check(Self.twice, true)])
            XCTAssertEqual(try Workflow.qa(&st), "acceptance_gate"); XCTAssertEqual(try followUps(), kept.map { "Follow-up: " + $0 })
        }
        var (_, st) = try inReview([Self.twice], ["passed": false, "findings": [finding("Crash", "P1"), closes]])
        XCTAssertNil(try Workflow.qaUnresolved(&st))
        try says("pass", [finding("Crash", "P1", "fixed"), finding("Message closes the editor", "P2", "fixed")], [check(Self.twice, true)])
        XCTAssertEqual(try Workflow.qa(&st), "acceptance_gate"); XCTAssertEqual(try followUps(), ["Follow-up: Faint ring"], "a re-check says so")
    }

    func testMinorFollowUpsPushOutNoSeriousOne() throws {
        try AppState.addFollowUps(slug, 1, [finding("Data loss", "P1")])
        for n in 1...25 { try AppState.addFollowUps(slug, 2, [finding("Polish \(n)", "P3")]) }
        let kept = try followUps()
        XCTAssertEqual(kept.count, 20); XCTAssertEqual(kept.first, "Follow-up: Polish 25"); XCTAssertEqual(kept.last, "Follow-up: Data loss"); XCTAssertFalse(kept.contains("Follow-up: Polish 6"))
    }

    /// The start of the app is no proof of what the reviewer has not seen, whatever else it reports, and after a repair as before.
    func testAMinorDefectHidesNoMissingProof() throws {
        let gap = finding("Nobody has heard it ring", "P2", "proof-gap"), open = [check(Self.rings, false, "real-device", "needs an iPhone")]
        for (earlier, findings) in [([:], [gap]), ([:], [gap, finding("Faint ring", "P3")]),
                                    (["passed": false, "findings": [finding("Crash", "P1")], "proof_gaps": [gap]], [finding("Crash", "P1", "fixed")])] as [(JSON, [JSON])] {
            var (_, st) = try inReview([Self.rings], earlier)
            try says("pass", findings, open)
            XCTAssertEqual(try Workflow.qa(&st), "acceptance_gate"); XCTAssertTrue(st["qa"]["gaps_only"].truthy, J(findings).dump()); XCTAssertEqual(st["qa"]["proof_gaps"].arr.first?["title"].s, "Nobody has heard it ring")
        }
        var (_, st) = try inReview([Self.rings], ["passed": false, "findings": [finding("Crash", "P1")], "proof_gaps": [gap]])
        try says("pass", [finding("Crash", "P1", "fixed")], [check(Self.rings, true, "real-device", "heard it")])
        XCTAssertEqual(try Workflow.qa(&st), "acceptance_gate"); XCTAssertFalse(st["qa"]["gaps_only"].truthy, "everything is seen by now")
    }

    /// A restart, or a limit, between the two turns: the first one's session goes on, and somebody else hears what the review is about.
    func testTheSecondTurnKnowsWhatItIsAbout() throws {
        var asked: [String] = []
        Providers.simAsked = { asked.append($0.prompt) }
        defer { Providers.simAsked = nil }
        let w = try Projects.enqueue(slug, "feature", "An app icon")
        let ask = { (part: String, session: JSON?) in try Experts.dispatch(w, "qa", "qa", "QA", "Look.", Schemas.qaReport, continueSession: session, part: part, fresh: part.isEmpty ? "" : "THE TASK") }
        let first = try ask("", nil).1["session"], again = try ask("", nil).1
        XCTAssertTrue(again["reused"].truthy); XCTAssertEqual(again["from"]["id"], first["id"]); XCTAssertFalse(first["id"].s.isEmpty)
        XCTAssertEqual(try ask("+", again["from"]).1["session"]["id"], first["id"])
        _ = try ask("+2", ["provider": "gone", "specialist": first["specialist"], "id": "sim-0"])
        XCTAssertEqual(asked.map { $0.contains("THE TASK") }, [false, false, true], asked.joined(separator: "\n---\n"))
    }

    /// Findings of the checks and of the proof gate are none of a review: those run again.
    func testOnlyAReviewLeavesDoubts() {
        XCTAssertEqual(Workflow.doubts(["qa": ["passed": false, "findings": [lost], "doubts": [lost]]]).count, 1)
        XCTAssertEqual(Workflow.doubts(["qa": ["passed": true, "findings": [lost]]]).count, 0)
        XCTAssertEqual(Workflow.doubts(["proof_failure": "checks", "qa": ["passed": false, "findings": [["title": "Check fails"]], "doubts": [lost]]]).map { $0["title"].s }, ["Deletes all data"])
    }

    func testADoubtLastsUntilTheCodeChanges() throws {
        let no: JSON = ["qa": ["verdict": "fail", "findings": [lost]], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": no], "codex": ["used_pct": 30, "data": no]])
        let w = try Projects.enqueue(slug, "feature", "Night mode")
        assertBlocked(w)
        try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
        XCTAssertTrue(try Workflow.reopen(w))
        var st = try Workflow.run(w)
        XCTAssertTrue(st["qa"]["passed"].truthy); XCTAssertEqual(st["qa"]["doubts"].arr.count, 1); XCTAssertFalse(st["reopened"].truthy, "the next review starts from the diff again")
        try Workflow.rerun(w, from: "qa"); st = try Workflow.run(w)
        XCTAssertEqual(st["qa"]["doubts"].arr.count, 1, "nothing has changed")
        try Workflow.rerun(w, from: "build"); st = try Workflow.run(w)
        XCTAssertTrue(st["qa"]["passed"].truthy); XCTAssertEqual(st["qa"]["doubts"].arr.count, 0)
    }

    /// QA's own test fails, and the fix round changes nothing. Neither another try nor an answer about something else makes that a pass.
    func testAFailingTestOfTheReviewStaysFailing() throws {
        try DB.kvSet("sim_checks", ["pass", "fail", "fail"])
        try qaAdds(Files.join(p["workdir"].s, "Tests/New.swift"), ["debug": ["files_changed": [], "fix_summary": "no change"]])
        let w = try Projects.enqueue(slug, "feature", "Night mode")
        assertBlocked(w)
        try Workflow.rerun(w, from: "acceptance_gate"); assertBlocked(w)
        XCTAssertTrue(try Workflow.reopen(w))
        let st = try Workflow.run(w), last = try XCTUnwrap(DB.one("SELECT commit_sha, result FROM evidence WHERE work_id=? ORDER BY id DESC LIMIT 1", w))
        XCTAssertEqual(st["verification"]["status"].s, "passed"); XCTAssertEqual([last["commit_sha"].s, last["result"].s], [Git.head(p["workdir"].s), "pass"])
    }

    /// The owner tries the rejected version on the phone and answers about something else.
    func testTheOwnersAnswerSettlesNoOtherFinding() throws {
        let no: JSON = ["qa": ["verdict": "fail", "findings": [lost]], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": no], "codex": ["used_pct": 30, "data": no]])
        let w = try Projects.enqueue(slug, "feature", "Alarm", payload: ["acceptance": ["A system alarm rings at the set time on an iPhone"]])
        assertBlocked(w)
        try Workflow.ownerVerification(w, passed: false, note: "too quiet", actor: "owner")
        for step in ["the answer", "a fix round without a change"] {
            let st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))
            XCTAssertFalse(st["qa"]["findings"].arr.contains { $0["title"] == lost["title"] }); XCTAssertEqual(Workflow.doubts(st).map { $0["title"].s }, ["Deletes all data"], step)
            if step == "the answer" { assertBlocked(w) }
        }
    }

    /// Pilot app #28 went back to its device run. The studio forgot over that which code QA had passed: a full review followed instead of a look at
    /// two changed tests, and the mere start of the app would have proved what QA had not seen.
    func testAStepAfterTheReviewKeepsItsVerdict() throws {
        for (step, passed, stands) in [("acceptance_gate", true, true), ("device", true, true), ("audit", true, true), ("verify", true, true), ("qa", true, false), ("build", true, false),
                                       ("acceptance_gate", false, false)] {
            let w = try Projects.enqueue(slug, "feature", "Night mode \(step) \(passed)")
            try Workflow.save(w, "", ["work_id": .int(w), "project": J(slug), "qa": ["commit": "abc", "passed": .bool(passed), "gaps_only": true], "blocked": "verification needed: AC1"])
            try Workflow.rerun(w, from: step)
            func verdict() throws -> String { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str)?["qa"]["commit"].s ?? "" }
            XCTAssertEqual(try verdict(), stands ? "abc" : "", "\(step) \(passed)")
            guard step == "acceptance_gate" else { continue }
            try Workflow.save(w, "", ["work_id": .int(w), "project": J(slug), "qa": ["commit": "abc", "passed": .bool(passed)], "blocked": "verification needed: AC1"])
            XCTAssertTrue(try Workflow.reopen(w))
            XCTAssertEqual(try verdict(), stands ? "abc" : "", "the owner tries again")
        }
    }

    /// The proof gate failed in between. What the review had found before is not forgotten over that.
    func testADoubtOutlivesFailedProof() throws {
        let no: JSON = ["qa": ["verdict": "fail", "findings": [lost]], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": no], "codex": ["used_pct": 30, "data": no]])
        let w = try Projects.enqueue(slug, "feature", "Night mode")
        assertBlocked(w)
        try DB.x("DELETE FROM evidence"); try DB.kvSet("sim_checks", ["fail"]); try Workflow.rerun(w, from: "acceptance_gate")
        assertBlocked(w)
        XCTAssertTrue(try Workflow.reopen(w))
        let st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))
        XCTAssertEqual(st["qa"]["findings"].arr.map { $0["title"].s }, ["Check fails at the candidate: sim"])
        XCTAssertEqual(Workflow.doubts(st).map { $0["title"].s }, ["Deletes all data"], "the next review has to hear of it")
    }
}
