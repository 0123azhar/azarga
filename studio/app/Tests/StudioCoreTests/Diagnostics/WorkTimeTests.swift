// Where the time of the work goes: per item, per stage with what the stage caught, and against the days before.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class WorkTimeTests: WorkflowBase {
    var t = 0.0
    override func setUpWithError() throws { try super.setUpWithError(); t = now() - 86400 }

    @discardableResult
    func span(_ kind: String, _ name: String, _ w: Int, _ from: Double, _ mins: Double, ok: Bool = true, parent: Int? = nil, tokens: Int = 0) -> Int {
        let id = Spans.open(kind, name, work: w, project: slug, parent: parent, started: t + from * 60)
        Spans.close(id, ok: ok, error: ok ? "" : "FAIL: x", usage: ["input": .int(tokens)], ended: t + (from + mins) * 60)
        return id
    }
    func event(_ w: Int, _ name: String, _ at: Double, _ data: JSON = [:]) throws {
        try DB.audit(name, project: slug, work: w, data)
        try DB.x("UPDATE audit SET ts=? WHERE seq=(SELECT MAX(seq) FROM audit)", t + at * 60)
    }
    /// Queued 5 min, then 30 min at work (build 10 with 4 min of tests, verify 2, debug 6, verify 2, qa 5), 60 min with the owner, done.
    func item() throws -> Int {
        let w = try DB.x("INSERT INTO work(project,kind,title,state,created,updated) VALUES(?,?,?,?,?,?)", slug, "fix", "Alarm", "done", t, t).lastRowId
        try event(w, "work.queued", 0); try event(w, "work.started", 5); try event(w, "work.blocked", 35); try event(w, "work.run_step", 95); try event(w, "work.started", 95); try event(w, "work.done", 96)
        let build = span("step", "build", w, 5, 10), agent = span("agent", "build:x", w, 5, 10, parent: build, tokens: 1000)
        span("tool", "mcp__studio__apple_test", w, 6, 4, parent: agent)
        span("step", "verify", w, 15, 2)
        span("agent", "debug:x", w, 17, 6, parent: span("step", "debug", w, 17, 6), tokens: 500)
        span("step", "verify", w, 23, 2)
        span("agent", "qa:x", w, 25, 5, parent: span("step", "qa", w, 25, 5))
        return w
    }

    func testAnItemsHoursAreSplitIntoWorkAndWaits() throws {
        let w = try item(), r = try XCTUnwrap(WorkTime.items(days: 7).first { $0["id"].int == w })
        XCTAssertEqual(r["agents"].dbl, 17, accuracy: 0.1); XCTAssertEqual(r["tests"].dbl, 8, accuracy: 0.1)
        XCTAssertEqual(r["studio"].dbl, 6, accuracy: 0.1)                 // 31 minutes of runs, less those
        XCTAssertEqual(r["owner"].dbl, 60, accuracy: 0.1); XCTAssertEqual(r["queued"].dbl, 5, accuracy: 0.1); XCTAssertEqual(r["quota"].dbl, 0)
        XCTAssertEqual(r["repairs"].int, 1); XCTAssertEqual(r["tokens"].int, 1500)
    }

    /// An agent asks for a test and a search in one breath, and the search waits behind the test: one minute passed, not two.
    func testWorkSideBySideIsCountedOnce() throws {
        let w = try DB.x("INSERT INTO work(project,kind,title,state,created,updated) VALUES(?,?,?,?,?,?)", slug, "fix", "Beside", "done", t, t).lastRowId
        try event(w, "work.started", 0); try event(w, "work.done", 10)
        let step = span("step", "build", w, 0, 10), agent = span("agent", "build:x", w, 0, 10, parent: step)
        span("tool", "mcp__studio__apple_test", w, 2, 4, parent: agent); span("tool", "mcp__studio__apple_build", w, 3, 4, parent: agent)
        let r = try XCTUnwrap(WorkTime.items(days: 7).first)
        XCTAssertEqual(r["tests"].dbl, 5, accuracy: 0.1); XCTAssertEqual(r["agents"].dbl, 5, accuracy: 0.1); XCTAssertEqual(r["studio"].dbl, 0, accuracy: 0.1)
    }

    func testWaitingGoesOnUntilNow() throws {
        let w = try DB.x("INSERT INTO work(project,kind,title,state,created,updated) VALUES(?,?,?,?,?,?)", slug, "fix", "Open", "blocked", t, t).lastRowId
        try event(w, "work.started", 0); try event(w, "work.blocked", 10)
        span("step", "build", w, 0, 10)
        XCTAssertEqual(try XCTUnwrap(WorkTime.items(days: 7).first)["owner"].dbl, 24 * 60 - 10, accuracy: 1)
    }

    func testAStageIsJudgedByWhatItCatches() throws {
        _ = try item()
        let rows = try WorkTime.stages(days: 7)
        let verify = try XCTUnwrap(rows.first { $0["step"].s == "verify" }), qa = try XCTUnwrap(rows.first { $0["step"].s == "qa" }), build = try XCTUnwrap(rows.first { $0["step"].s == "build" })
        XCTAssertEqual(verify["runs"].int, 2); XCTAssertEqual(verify["caught"].int, 1); XCTAssertEqual(verify["per_catch"].dbl, 4, accuracy: 0.1)
        XCTAssertEqual(qa["caught"].int, 0); XCTAssertTrue(qa["checks"].truthy)
        XCTAssertFalse(build["checks"].truthy); XCTAssertEqual(rows.first?["step"].s, "build", "the longest first")
        XCTAssertEqual(rows.reduce(0) { $0 + $1["share"].dbl }, 100, accuracy: 1)
    }

    func testTheWeekIsComparedWithTheOneBefore() throws {
        _ = try item()
        t -= 7 * 86400
        for _ in 0..<3 { _ = try item() }
        let rows = try WorkTime.trend(days: 7), m = Dictionary(uniqueKeysWithValues: rows.map { ($0["id"].s, $0) })
        let minutes = try XCTUnwrap(m["minutes"]), repairs = try XCTUnwrap(m["repairs"])
        XCTAssertEqual(minutes["now"].dbl, 31, accuracy: 0.1); XCTAssertEqual(minutes["before"].dbl, 31, accuracy: 0.1)
        XCTAssertEqual(minutes["n"].int, 1); XCTAssertEqual(minutes["n_before"].int, 3)
        XCTAssertTrue(minutes["few"].truthy, "one item proves no trend")
        XCTAssertEqual(repairs["now"].dbl, 1)
        XCTAssertTrue(CLI.main(["diag", "time"]).out.contains("verify"))
    }

    func testNothingRecordedIsNoFailure() throws {
        XCTAssertEqual(try WorkTime.items(days: 7).count, 0); XCTAssertEqual(try WorkTime.stages(days: 7).count, 0)
        XCTAssertTrue(CLI.main(["diag", "time"]).out.hasPrefix("OK"))
    }
}
