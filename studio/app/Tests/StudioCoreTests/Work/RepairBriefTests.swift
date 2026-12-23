import XCTest
@testable import StudioCore

final class RepairBriefTests: Base {
    func failure(_ summary: String, _ errors: [String] = []) -> JSON {
        [["target": "iOS Simulator", "result": "fail", "summary": J(summary), "errors": J(errors)]]
    }

    func testClassifiesStableCompilerFailureAndKeepsFirstTryCheap() {
        let first = RepairBrief.make(1, state: [:], failing: failure("App/Timer.swift:42: error: cannot find 'alarm' in scope"), round: 1)
        let moved = RepairBrief.make(1, state: [:], failing: failure("App/Timer.swift:99: error: cannot find 'alarm' in scope"), round: 1)
        XCTAssertEqual(first["category"].s, "compile")
        XCTAssertEqual(first["tier"].s, "cheap")
        XCTAssertEqual(first["fingerprint"].s, moved["fingerprint"].s)
        XCTAssertEqual(first["selected"].s, "compiler-diagnostic")
    }

    func testStartsFreshOnlyForANewProblemOrLargeContinuedSession() throws {
        let work = try project()
        try DB.x("INSERT INTO steps(work_id,project,node,session_id,state,tokens) VALUES(?,?,?,?,?,?)",
                 work, "demo", "debug", "same-session", "done", #"{"input":90000,"output":1}"#)
        let observed = RepairBrief.make(work, state: [:], failing: failure("XCTAssertEqual failed"), round: 2)
        let prior: JSON = ["session": ["id": "same-session"], "repair": ["fingerprint": observed["fingerprint"]]]
        let large = RepairBrief.make(work, state: prior, failing: failure("XCTAssertEqual failed"), round: 2)
        XCTAssertTrue(large["fresh"].truthy)
        XCTAssertTrue(large["reason"].s.contains("90000"))

        try Config.set("repair.session_max_fresh", 0)
        let same: JSON = ["session": ["id": "same-session"], "repair": ["fingerprint": large["fingerprint"]]]
        let retained = RepairBrief.make(work, state: same, failing: failure("XCTAssertEqual failed"), round: 2)
        XCTAssertFalse(retained["fresh"].truthy)
        XCTAssertEqual(retained["tier"].s, "standard")
    }

    func testQaFindingUsesItsOwnEvidenceAndFingerprint() {
        let a: JSON = [["severity": "P1", "title": "Alarm never fires", "detail": "The completion path is skipped.", "file": "App/Alarm.swift"]]
        let b: JSON = [["severity": "P1", "title": "Alarm never fires", "detail": "The notification is scheduled twice.", "file": "App/Alarm.swift"]]
        let first = RepairBrief.make(1, state: [:], failing: a, round: 1)
        let changed = RepairBrief.make(1, state: [:], failing: b, round: 1)
        XCTAssertEqual(first["category"].s, "qa")
        XCTAssertNotEqual(first["fingerprint"].s, changed["fingerprint"].s)
        XCTAssertTrue(first["evidence"].strings.joined().contains("Alarm never fires"))
    }

    func testContinuedSessionKeepsItsTierUnlessEscalatingToDeep() {
        let s: JSON = ["session": ["id": "build-session", "tier": "standard"]]
        let kept = RepairBrief.make(1, state: s, failing: failure("XCTAssertEqual failed"), round: 1)
        XCTAssertEqual(kept["tier"].s, "standard")
        XCTAssertFalse(kept["fresh"].truthy)
        let deep = RepairBrief.make(1, state: s, failing: failure("XCTAssertEqual failed"), round: 3)
        XCTAssertEqual(deep["tier"].s, "deep")
        XCTAssertTrue(deep["fresh"].truthy)
    }

    func testDeepIsReservedForTheLastBoundedRepair() {
        let b = RepairBrief.make(1, state: [:], failing: failure("EXC_BAD_ACCESS at Camera.start"), round: 3)
        XCTAssertEqual(b["category"].s, "runtime")
        XCTAssertEqual(b["tier"].s, "deep")
    }
}
