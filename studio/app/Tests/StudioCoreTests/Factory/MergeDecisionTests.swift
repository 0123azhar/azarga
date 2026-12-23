// What the studio does next with a pull request: one rule per test, on plain values.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class MergeDecisionTests: XCTestCase {
    private func pull(_ change: (inout JSON) -> Void = { _ in }) -> PullRequest {
        var j: JSON = ["state": "OPEN", "headRefOid": "h1", "mergeable": "MERGEABLE", "isDraft": false, "statusCheckRollup": [], "reviews": []]
        change(&j)
        return PullRequest(j)
    }
    private func check(_ name: String, _ conclusion: String, status: String = "COMPLETED") -> JSON {
        ["__typename": "CheckRun", "name": J(name), "status": J(status), "conclusion": J(conclusion), "detailsUrl": "https://github.com/a/b/actions/runs/77/job/1"]
    }
    private func review(_ who: String, _ state: String, on commit: String = "h1", as role: String = "MEMBER", at: String = "2026-01-01") -> JSON {
        ["author": ["login": J(who)], "authorAssociation": J(role), "state": J(state), "body": "Rename it.", "submittedAt": J(at), "commit": ["oid": J(commit)]]
    }
    private func next(_ pr: PullRequest, behind: Bool = false, reasons: [String] = [], answer: MergeDecision.Answer = .none) -> MergeDecision.Step {
        MergeDecision.next(pr, head: "h1", behind: behind, reasons: reasons, answer: answer)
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
        let d = { MergeDecision.next($0, head: "h1", behind: false, reasons: [], answer: .none, starting: true) }
        guard case .wait = d(pull()) else { return XCTFail() }
        XCTAssertEqual(d(pull { $0["statusCheckRollup"] = [self.check("test", "SUCCESS")] }), .merge)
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
