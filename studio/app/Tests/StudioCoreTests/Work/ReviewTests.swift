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
        let again = Workflow.whatToReview(["base": "abc123", "reopened": true], [lost])
        for part in ["git diff abc123..HEAD", "reopened", "criteria against the code as it is now", "- P0 Deletes all data (App/A.swift)"] { XCTAssertTrue(again.contains(part), "\(part): \(again)") }
        XCTAssertFalse(again.contains("read only code it touches"))
        XCTAssertFalse(Workflow.whatToReview(["reopened": true], []).contains("git diff"), "it has no change of its own")
        XCTAssertTrue(Workflow.recheckPrompt(["findings": [], "doubts": [lost]], since: "abc123", acc: []).contains("- P0 Deletes all data"))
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
