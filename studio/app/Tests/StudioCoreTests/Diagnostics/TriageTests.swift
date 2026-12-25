// The live triage: only what stops work or risks something is a problem, each finding says what to do, and one click does it when that is safe.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class TriageTests: WorkflowBase {
    func finding(_ title: String) throws -> Diag.Finding? { try Diag.triage().first { $0.title.contains(title) } }

    func testEveryProblemAndWarningSaysWhatToDo() throws {
        let w = try Projects.enqueue(slug, "fix", "One")
        try DB.workSet(w, ["state": "running"])
        try DB.kvSet("paused_all", true)
        try DB.x("INSERT INTO approvals(id,project,work_id,action,state,requested,expires) VALUES('a1',?,?,'release','pending',?,?)", slug, w, now() - 7200, now() - 3600)
        for i in 0..<3 { Spans.close(Spans.open("tool", "term_run", work: w + i, project: slug), ok: false, error: "No such tool available: term_run \(i)") }
        let bad = try Diag.triage().filter { $0.level < 2 }
        XCTAssertGreaterThanOrEqual(bad.count, 4)
        for f in bad { XCTAssertFalse(f.todo.isEmpty, f.title) }
        XCTAssertEqual(Set(bad.map(\.id)).count, bad.count, "each has an id of its own: \(bad.map(\.id))")
    }

    func testFailuresThatStopNothingAreNoProblems() throws {
        for i in 0..<5 { Spans.close(Spans.open("tool", "term_run", work: 1 + i % 2, project: slug), ok: false, error: "No such tool available: term_run \(i)") }
        XCTAssertEqual(try Diag.triage().filter { $0.level == 0 }.map(\.title), [])
        XCTAssertEqual(try finding("keeps happening")?.level, 1)
    }

    /// "3 probe(s), 0 failed" was shown as an error in every log of a device run.
    func testLinesThatSayNothingFailedAreNoErrors() throws {
        for line in ["hardware run pass: ran 20s without a crash; 3 probe(s), 0 failed", "Executed 12 tests, with 0 failures (0 unexpected)", "build: 0 errors, 2 warnings", "no errors found"] {
            XCTAssertFalse(Diag.isError(line), line)
        }
        for line in ["error: cannot find 'x' in scope", "3 passed, 1 failed", "fatal: not a git repository", "Traceback (most recent call last):", "10 failed"] {
            XCTAssertTrue(Diag.isError(line), line)
        }
    }

    /// A red test in an item's activity log is its work, not the studio's trouble.
    func testOnlyTheStudiosOwnLogsAreSearchedForErrors() throws {
        try Files.write(Activity.path(7), "error: a test is red\n")
        XCTAssertNil(try finding("recent log"))
        try Files.write(Files.join(Diag.logDir(), "remote.log"), "fatal: port in use\n")
        XCTAssertEqual(try finding("recent log")?.detail.first?.contains("port in use"), true)
    }

    func testRecordsOfItemsThatWaitOrEndedAreNoWarning() throws {
        let w = try Projects.enqueue(slug, "fix", "One")
        try DB.workSet(w, ["state": "blocked"])
        try Scheduler.recordFailure(slug, w, "QA P1", "x", next: "owner")
        XCTAssertEqual(try finding("failure record")?.level, 2)
        try DB.workSet(w, ["state": "running"])
        XCTAssertEqual(try finding("failure record")?.level, 1)
    }

    func testAnItemThatGoesRoundInCirclesIsNamedOnce() throws {
        for _ in 0..<5 { for s in ["debug", "verify", "qa"] { Spans.close(Spans.open("step", s, work: 9, project: slug), ok: true) } }
        let f = try XCTUnwrap(finding("repair rounds"))
        XCTAssertEqual(f.works, [9]); XCTAssertTrue(f.title.contains("5"), f.title)
    }

    func testAFixIsOneClickAndNothingElse() throws {
        try DB.kvSet("paused_all", true)
        XCTAssertEqual(try finding("paused")?.fix, "resume")
        XCTAssertTrue(try Diag.fix("resume")["ok"].truthy)
        XCTAssertNil(try finding("paused"))

        let w = try Projects.enqueue(slug, "fix", "One")
        try DB.workSet(w, ["state": "done"])
        let lost = Spans.open("step", "plan", work: w, project: slug)
        XCTAssertEqual(try finding("never closed")?.fix, "spans")
        XCTAssertTrue(try Diag.fix("spans")["ok"].truthy)
        XCTAssertNil(try finding("never closed"))
        XCTAssertTrue(try DB.one("SELECT error FROM spans WHERE id=?", lost)?["error"].s.contains("closed by diagnostics") ?? false)
        XCTAssertThrowsError(try Diag.fix("format-disk"))
    }

    /// The finding says that a new reading ends the wait, so the button has to end it.
    func testReadingTheUsageAgainEndsAStaleWait() throws {
        let keychain = DirectUsage.keychain
        defer { DirectUsage.keychain = keychain }
        DirectUsage.keychain = { _ in ("denied", nil, "User canceled") }
        for p in ["claude", "codex"] { try Config.set("usage_fallback.\(p)", "never") }
        let w = try DB.x("INSERT INTO work(project,kind,title,state,not_before,created,updated) VALUES(?,?,?,?,?,?,?)", slug, "fix", "Waits", "waiting_quota", now() + 9000, now(), now()).lastRowId
        try DB.kvSet("paused_all", true)                                  // nothing starts here
        let r = try Diag.fix("usage")
        XCTAssertEqual(try DB.work(w)?["not_before"].dbl, 0)
        XCTAssertTrue(r["message"].s.contains("Claude") && r["message"].s.contains("not read") && r["message"].s.contains("1 waiting item"), r["message"].s)
    }

    /// The badge in the sidebar and the headline count the same.
    func testTheHeadlineSaysWhetherWorkIsStopped() throws {
        XCTAssertEqual(Diag.headline([]).title, "Nothing is stopping work")
        let stop = Diag.Finding("x", 0, "x"), care = Diag.Finding("y", 1, "y")
        XCTAssertEqual(Diag.headline([stop, care]).title, "1 problem needs you")
        XCTAssertEqual(Diag.headline([care, care]).title, "Nothing is stopping work"); XCTAssertEqual(Diag.headline([care, care]).more, "2 things to look at")
    }
}
