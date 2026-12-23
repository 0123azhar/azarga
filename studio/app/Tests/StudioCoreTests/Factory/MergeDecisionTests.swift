// What the studio does next with a pull request: one rule per test, on plain values.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class MergeDecisionTests: XCTestCase {
    private func pull(_ change: (inout JSON) -> Void = { _ in }) -> PullRequest {
        var j: JSON = ["state": "OPEN", "headRefOid": "h1", "baseRefName": "main", "mergeable": "MERGEABLE", "isDraft": false, "statusCheckRollup": [], "reviews": []]
        change(&j)
        return PullRequest(j)
    }
    private func check(_ name: String, _ conclusion: String, status: String = "COMPLETED") -> JSON {
        ["__typename": "CheckRun", "name": J(name), "status": J(status), "conclusion": J(conclusion), "detailsUrl": "https://github.com/a/b/actions/runs/77/job/1"]
    }
    private func review(_ who: String, _ state: String, on commit: String = "h1", as role: String = "MEMBER", at: String = "2026-01-01") -> JSON {
        ["author": ["login": J(who)], "authorAssociation": J(role), "state": J(state), "body": "Rename it.", "submittedAt": J(at), "commit": ["oid": J(commit)]]
    }
    private func next(_ pr: PullRequest, behind: Bool = false, reasons: [String] = [], answer: MergeDecision.Answer = .none, heard: String = "", settled: Bool = true) -> MergeDecision.Step {
        MergeDecision.next(pr, head: "h1", base: "main", behind: behind, reasons: reasons, answer: answer, heard: heard, settled: settled)
    }

    func testAChangeThatHoldsUpIsMerged() {
        XCTAssertEqual(next(pull()), .merge)
        XCTAssertEqual(next(pull { $0["statusCheckRollup"] = [self.check("test", "SUCCESS"), self.check("docs", "SKIPPED")] }), .merge)
    }

    func testSomebodyElseFinishedIt() {
        XCTAssertEqual(next(pull { $0["state"] = "MERGED"; $0["mergeCommit"] = ["oid": "m1"] }), .merged("m1"))
        XCTAssertEqual(next(pull { $0["state"] = "CLOSED" }), .closed)
    }

    /// A commit that the studio did not make was not checked by it, whatever else the pull request says.
    func testForeignCommitsHandItToTheOwner() {
        guard case .leave = next(pull { $0["headRefOid"] = "h2"; $0["statusCheckRollup"] = [self.check("test", "FAILURE")] }) else { return XCTFail() }
    }

    func testWhatIsWrongGoesBackToTheAgentsBeforeAnybodyIsAsked() {
        let red = pull { $0["statusCheckRollup"] = [self.check("lint", "SUCCESS"), self.check("test", "FAILURE")] }
        guard case .fix(.checks(let failed)) = next(red, reasons: ["trial"]) else { return XCTFail() }
        XCTAssertEqual(failed.map(\.name), ["test"]); XCTAssertEqual(failed.first?.run, "77")
        XCTAssertEqual(next(pull { $0["mergeable"] = "CONFLICTING" }, reasons: ["trial"]), .fix(.conflict))
        XCTAssertEqual(next(pull { $0["statusCheckRollup"] = [["__typename": "StatusContext", "context": "ci", "state": "ERROR"]] }),
                       .fix(.checks([.init(name: "ci", result: .fail, url: "")])))
    }

    /// No agent can fix a run that somebody cancelled or that waits for a permission.
    func testAStoppedCheckIsNotADefect() {
        for conclusion in ["CANCELLED", "ACTION_REQUIRED", "STALE"] {
            guard case .wait(let why) = next(pull { $0["statusCheckRollup"] = [self.check("test", conclusion)] }) else { return XCTFail(conclusion) }
            XCTAssertTrue(why.contains("test"), why)
        }
    }

    func testRequestedChangesCountOncePerCommitAndOnlyFromTheTeam() {
        XCTAssertEqual(next(pull { $0["reviews"] = [self.review("ann", "CHANGES_REQUESTED")] }), .fix(.review(["ann: Rename it."])))
        guard case .wait(let why) = next(pull { $0["reviews"] = [self.review("ann", "CHANGES_REQUESTED", on: "h0")] }) else { return XCTFail() }
        XCTAssertTrue(why.contains("ann"), why)                                               // answered with a new commit: it is ann's turn
        XCTAssertEqual(next(pull { $0["reviews"] = [self.review("eve", "CHANGES_REQUESTED", as: "NONE")] }), .merge)
        XCTAssertEqual(next(pull { $0["reviews"] = [self.review("ann", "CHANGES_REQUESTED", at: "2026-01-01"), self.review("ann", "APPROVED", at: "2026-01-02")] }), .merge)
        guard case .fix = next(pull { $0["reviews"] = [self.review("ann", "CHANGES_REQUESTED", at: "2026-01-01"), self.review("ann", "COMMENTED", at: "2026-01-02")] })
        else { return XCTFail("a comment does not take a request back") }
    }

    func testItWaitsForWhatIsNotDecidedYet() {
        for change: (inout JSON) -> Void in [{ $0["statusCheckRollup"] = [self.check("test", "", status: "IN_PROGRESS")] }, { $0["mergeable"] = "UNKNOWN" },
                                             { $0["isDraft"] = true }, { $0["reviewDecision"] = "REVIEW_REQUIRED" }] {
            guard case .wait = next(pull(change), reasons: ["trial"], answer: .approved) else { return XCTFail() }
        }
    }

    /// GitHub needs a moment until it lists the checks of a new commit. An empty list then says nothing.
    func testNoChecksYetIsNotNoChecks() {
        for pr in [pull(), pull { $0["statusCheckRollup"] = [self.check("test", "SUCCESS")] }] {
            guard case .wait = next(pr, reasons: ["trial"], settled: false) else { return XCTFail() }
        }
        guard case .fix = next(pull { $0["statusCheckRollup"] = [self.check("test", "FAILURE")] }, settled: false) else { return XCTFail("a failure is one, however early") }
    }

    /// GitHub lists every run of a commit, also those that a later one has replaced.
    func testOnlyTheLastRunOfACheckCounts() {
        func at(_ j: JSON, _ from: String, _ to: String, in workflow: String = "CI") -> JSON {
            var j = j; j["startedAt"] = J(from); j["completedAt"] = J(to); j["workflowName"] = J(workflow); return j
        }
        let runs = { (list: [JSON]) in self.next(self.pull { $0["statusCheckRollup"] = .array(list) }) }
        let pass = check("test", "SUCCESS"), fail = check("test", "FAILURE"), stop = check("test", "CANCELLED")
        XCTAssertEqual(runs([at(stop, "10:00", "10:02"), at(pass, "10:01", "10:05")]), .merge)
        XCTAssertEqual(runs([at(fail, "10:00", "10:02"), at(pass, "10:03", "10:05")]), .merge)
        guard case .fix = runs([at(pass, "10:00", "10:02"), at(fail, "10:03", "10:05")]) else { return XCTFail("the last one fails") }
        guard case .fix = runs([at(fail, "10:00", "10:04"), at(pass, "10:00", "10:05")]) else { return XCTFail("both ran at once, for two events") }
        guard case .fix = runs([at(fail, "10:00", "10:02"), at(pass, "10:03", "10:05", in: "Docs")]) else { return XCTFail("another workflow has a check of the same name") }
        guard case .fix = runs([at(fail, "10:00", "10:02"), at(stop, "10:03", "10:05")]) else { return XCTFail("a stopped run proves nothing") }
        guard case .wait = runs([at(fail, "10:00", "10:02"), at(check("test", "", status: "QUEUED"), "0001-01-01", "0001-01-01")]) else { return XCTFail("it runs again") }
    }

    /// It would merge into a branch that it was never checked with.
    func testAnotherBaseHandsItToTheOwner() {
        guard case .leave(let why) = next(pull { $0["baseRefName"] = "release" }) else { return XCTFail() }
        XCTAssertTrue(why.contains("release"), why)
    }

    func testTheTeamCanAskByComment() {
        func say(_ text: String, _ at: String, as role: String = "OWNER") -> JSON { ["author": ["login": "me"], "authorAssociation": J(role), "body": J(text), "createdAt": J(at)] }
        let asked = pull { $0["comments"] = [say("/fix Rename it", "10:00"), say("/fixes nothing", "10:01"), say("/fix leave", "10:02", as: "NONE"), say("thanks", "10:03")] }
        XCTAssertEqual(next(asked), .fix(.review(["me: Rename it"])))
        XCTAssertEqual(next(asked, heard: "10:00"), .merge)
    }

    func testTheOwnerIsAskedOnceAndTheAnswerHolds() {
        XCTAssertEqual(next(pull(), reasons: ["trial"]), .ask(["trial"]))
        guard case .wait = next(pull(), reasons: ["trial"], answer: .pending) else { return XCTFail() }
        guard case .leave = next(pull(), reasons: ["trial"], answer: .denied) else { return XCTFail() }
        XCTAssertEqual(next(pull(), reasons: ["trial"], answer: .approved), .merge)
    }

    /// Nothing is merged that was not checked on top of the base branch, also after the owner's yes.
    func testABaseThatMovedIsTakenInFirst() {
        XCTAssertEqual(next(pull(), behind: true), .update)
        XCTAssertEqual(next(pull(), behind: true, reasons: ["trial"], answer: .approved), .update)
        XCTAssertEqual(next(pull(), behind: true, reasons: ["trial"]), .ask(["trial"]))        // no build for a change that nobody wants
    }
}
