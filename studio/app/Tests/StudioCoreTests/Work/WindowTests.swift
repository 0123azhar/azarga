// What the window shows and keeps beside AppState: the studio's questions and their answers, drafts, and the header of a work item's window.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class QuestionTests: WorkflowBase {
    private let criteria = ["The alarm rings at the set time while the phone is locked and its sound is set to silent",
                            "The notification banner appears on the lock screen", "The alarm rings again after a restart of the phone"]

    private func asked(_ acceptance: [String]) throws -> (work: Int, question: Question) {
        let w = try Projects.enqueue(slug, "fix", "Wake-up alarm", payload: ["instructions": "Fix the wake-up alarm", "acceptance": J(acceptance)])
        assertBlocked(w)
        try DB.workSet(w, ["state": "blocked", "blocker": try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))["blocked"].s])
        return (w, try XCTUnwrap(Question.about(slug, in: try AppState.state()).first { $0.work == w }))
    }

    /// The window had one button per failed check, and pressing it records every other check as working. With two that fail, one of them got the
    /// owner's word that it works.
    func testTwoFailedChecksAreAnsweredTogether() throws {
        let (w, q) = try asked(criteria)
        XCTAssertEqual(q.checks.map(\.id), ["AC1", "AC2", "AC3"])
        XCTAssertEqual(q.checks.dropFirst().first?.text, criteria[1])
        XCTAssertEqual(q.buttons, [Decide.verified, Decide.later], "a failed check is ticked, it has no button")
        XCTAssertTrue(try AppState.act(w, q.failing(["AC3", "AC1"]))["ok"].truthy)
        let said = try DB.q("SELECT check_name, result FROM evidence WHERE work_id=? AND kind='owner-observed' ORDER BY check_name", w)
        XCTAssertEqual(said.map { "\($0["check_name"].s) \($0["result"].s)" }, ["AC1 fail", "AC2 pass", "AC3 fail"])
    }

    /// It said "STUCK (blocked): verification needed: AC1 (physical device, owner check)", and listed every check twice, the first time cut off.
    func testQuickChecksAreAskedOnceAndInPlainWords() throws {
        let (w, q) = try asked(criteria)
        XCTAssertTrue(q.text.contains("THE STUDIO ASKS YOU TO CHECK:  On a physical iPhone or iPad, check the points below for commit "), q.text)
        XCTAssertTrue(q.text.contains(", then answer Works, or name the check that fails."), q.text)
        for c in criteria { XCTAssertEqual(q.text.components(separatedBy: c).count, 2, "\(c)\n\(q.text)") }
        XCTAssertFalse(q.text.contains("The reviewer says"), "it said nothing")
        try DB.x("UPDATE wf SET state=json_set(state,'$.verification.notes',json('[\"Lock it first.\",\"\",\"\"]')) WHERE work_id=?", w)
        let noted = try XCTUnwrap(Question.about(work: w, in: try AppState.state()))
        XCTAssertTrue(noted.text.contains(criteria[0] + "\nThe reviewer says: Lock it first.\n\n[AC2]"), noted.text)
        XCTAssertEqual(noted.checks.map(\.text), q.checks.map(\.text), "the answers name the check alone")
        let page = try XCTUnwrap(AppState.apps().first { $0["slug"].s == slug })["now"].s, own = try XCTUnwrap(WorkGlance.read(w)).why
        XCTAssertEqual(page, "Now: #\(w) “Wake-up alarm” is built and tested, and needs your check.")
        for text in [q.text, page, own] { XCTAssertFalse(text.contains("verification needed") || text.contains("STUCK"), text) }
        // Six finished features read "blocked=5" in the status and "blocked, needs you" on the app's page, as if nothing had got done.
        let other = try Projects.enqueue(slug, "feature", "Snooze")
        try DB.workSet(other, ["state": "blocked", "blocker": "verification needed: AC1 (owner check)", "next_action": "Try it"])
        XCTAssertEqual(try AppState.apps().first { $0["slug"].s == slug }?["now"].s, "Now: #\(other) “Snooze” is built and tested, and needs your check. So does one other item.")
        var out = CLI.Out()
        try CLI.status(slug, &out)
        XCTAssertTrue(out.rows.contains { $0.contains("built and tested, ready for you to try: Snooze") }, out.rows.joined(separator: "\n"))
    }

    /// An answer waits some seconds for an Undo. When the work was built again meanwhile and stopped for the same reason, the question read the
    /// same, and the owner's "it works" counted for a build that nobody had tested.
    func testTheSameWordsAboutTheNextBuildAreAnotherQuestion() throws {
        let w = try asked(criteria).work
        func stopped(at commit: String) throws -> Question {
            var st = try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].str))
            st["blocked"] = "token budget: work #\(w) used its 400k-token limit"
            st["candidate_sha"] = J(commit)
            try DB.x("UPDATE wf SET state=? WHERE work_id=?", st.dump(), w)
            try DB.workSet(w, ["state": "blocked", "blocker": st["blocked"].s, "next_action": ""])
            return try XCTUnwrap(Question.about(work: w, in: AppState.state()))
        }
        let shown = try stopped(at: String(repeating: "a", count: 40)), next = try stopped(at: String(repeating: "b", count: 40))
        XCTAssertEqual([shown.text], [next.text])
        XCTAssertTrue(next.buttons.contains(Decide.verified))
        XCTAssertFalse(try AppState.act(w, Decide.verified, asked: shown.key)["ok"].truthy)
        XCTAssertEqual(try DB.q("SELECT id FROM evidence WHERE work_id=? AND kind='owner-observed'", w).count, 0)
        XCTAssertTrue(try AppState.act(w, Decide.verified, asked: next.key)["ok"].truthy)
    }

    func testOneCheckKeepsItsTwoButtons() throws {
        let q = try asked([criteria[0]]).question
        XCTAssertEqual(q.checks.count, 0)
        XCTAssertEqual(q.buttons, [Decide.verified, Decide.stillFails, Decide.later])
    }

    /// "Resume" on the app's page started such an item, and it came back with the same question.
    func testTryingAgainHelpsOnlyWhereItIsOffered() throws {
        let (w, q) = try asked(criteria)
        XCTAssertFalse(q.canRetry)
        XCTAssertTrue(AppState.updateWork(w, action: "resume")["ok"].truthy)
        assertBlocked(w)
        try DB.workSet(w, ["state": "failed", "blocker": "", "last_result": "the disk is full"])
        try DB.x("DELETE FROM wf WHERE work_id=?", w)
        XCTAssertTrue(try XCTUnwrap(Question.about(work: w, in: try AppState.state())).canRetry)
    }

    func testAQuestionIsShownWithItsOwnApp() throws {
        let other = try project("other")
        try DB.workSet(other, ["state": "blocked", "blocker": "the device is locked"])
        let state = try AppState.state()
        XCTAssertEqual(Question.about("other", in: state).map(\.work), [other])
        XCTAssertEqual(Question.about(slug, in: state).map(\.work), [])
        XCTAssertNil(Question.about(work: other + 1, in: state))
    }
}

final class WorkDraftTests: XCTestCase {
    /// Another page, another app or a closed window lost what was typed in "Describe new work".
    func testEveryAppKeepsItsOwnDraft() {
        var drafts = WorkDrafts()
        drafts["a"].title = "Add a snooze button"
        drafts["b"].kind = "fix"
        XCTAssertEqual([drafts["a"].title, drafts["b"].title, drafts["c"].title], ["Add a snooze button", "", ""])
        XCTAssertEqual(drafts["b"].kind, "fix")
    }

    /// The text that was not queued was dropped when the owner had begun the next one.
    func testWhatWasNotQueuedIsNeverLost() {
        var drafts = WorkDrafts()
        drafts["a"].title = "First"; drafts["a"].kind = "fix"
        let sent = drafts.take("a")
        XCTAssertEqual([sent.title, drafts["a"].title, drafts["a"].kind], ["First", "", "fix"])
        drafts.putBack("a", sent)
        XCTAssertEqual(drafts["a"], sent)
        let again = drafts.take("a")
        drafts["a"].title = "Second"
        drafts.putBack("a", again)
        XCTAssertEqual(drafts["a"].title, "First\nSecond")
    }

    /// Chosen for iPadOS, which the app then stopped building for: the menu showed nothing, and the work was still queued for iPadOS.
    func testAnOSThatIsNoLongerBuiltIsNotChosen() {
        var d = WorkDraft()
        d.os = "ipados"
        XCTAssertEqual(d.os(among: ["ios", "ipados"]), "ipados")
        XCTAssertEqual(d.os(among: ["ios"]), "")
    }
}

final class WorkGlanceTests: Base {
    /// After a crash the main window said "queued" and the item's own window "running".
    func testCutOffWorkIsNotShownAsRunning() throws {
        let w = try project()
        try DB.workSet(w, ["state": "running", "stage": "build"])
        XCTAssertEqual(try AppState.apps()[0]["work"][0]["state"].s, "queued")
        XCTAssertEqual(try XCTUnwrap(WorkGlance.read(w)).state, "queued")
    }

    func testAnItemThatWaitsSaysWhy() throws {
        let w = try project()
        func why() throws -> String { try XCTUnwrap(WorkGlance.read(w)).why }
        XCTAssertEqual(try why(), "")
        try DB.workSet(w, ["state": "blocked", "blocker": "the iPhone is locked", "next_action": "Unlock it"])
        XCTAssertEqual(try why(), "the iPhone is locked. What it needs: Unlock it")
        try DB.workSet(w, ["state": "failed", "blocker": "", "next_action": "", "last_result": "the disk is full"])
        XCTAssertEqual(try why(), "the disk is full")
        try DB.workSet(w, ["state": "waiting_quota", "blocker": "no provider has quota", "not_before": 0])
        XCTAssertEqual(try why(), "Waits for quota, re-checking now: no provider has quota")
        try DB.workSet(w, ["state": "queued", "blocker": ""])
        try Projects.pauseAll(true)
        XCTAssertEqual(try why(), "Starts after Resume everything.")
        XCTAssertNil(try WorkGlance.read(w + 1))
    }
}
