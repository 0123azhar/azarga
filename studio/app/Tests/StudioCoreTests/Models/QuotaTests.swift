// Quota readings, labels, reserve and throttle.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainTools

final class QuotaTests: Base {
    func testLabels() throws {
        let st = try Quota.providerState("claude")
        XCTAssertEqual(st["label"].s, "unavailable"); XCTAssertTrue(st["eligible"].truthy)   // bounded mode
        try fresh("claude_sub", 30)
        XCTAssertEqual(try Quota.effective(Quota.latest("claude_sub")["five_hour"]!)["label"].s, "provider-reported")
        try DB.x("UPDATE quota SET ts=?", now() - 4000)
        XCTAssertEqual(try Quota.effective(Quota.latest("claude_sub")["five_hour"]!)["label"].s, "stale")
        try DB.x("UPDATE quota SET resets_at=?", now() - 10)
        let e = try Quota.effective(Quota.latest("claude_sub")["five_hour"]!)
        XCTAssertEqual(e["label"].s, "estimated"); XCTAssertEqual(e["used_pct"].dbl, 0)
        try Quota.setManual("codex_sub", "seven_day", 40)
        XCTAssertEqual(try Quota.effective(Quota.latest("codex_sub")["seven_day"]!)["label"].s, "manual")
        XCTAssertThrowsError(try Quota.setManual("nope", "five_hour", 1))
    }

    /// A number that was typed in without a reset time blocked its provider until somebody typed in another one.
    func testATypedInReadingEndsWithItsWindow() throws {
        for (win, days) in [("five_hour", 0.25), ("seven_day", 8.0)] {
            try Quota.setManual("claude_sub", win, 96)
            XCTAssertFalse(try Quota.providerState("claude")["eligible"].truthy, win)
            try DB.x("UPDATE quota SET ts=ts-?", days * 43200)                // half of it: it still holds
            XCTAssertFalse(try Quota.providerState("claude")["eligible"].truthy, win)
            try DB.x("UPDATE quota SET ts=ts-?", days * 43200)
            XCTAssertTrue(try Quota.providerState("claude")["eligible"].truthy, win)
        }
    }

    func testReserveThrottleAndBoundedCap() throws {
        try fresh("claude_sub", 85)                                           // reserve 20% -> inside reserve
        var st = try Quota.providerState("claude")
        XCTAssertFalse(st["eligible"].truthy)
        XCTAssertTrue(st["reason"].s.contains("reserve"))
        try fresh("claude_sub", 50)
        st = try Quota.providerState("claude")
        XCTAssertTrue(st["eligible"].truthy); XCTAssertEqual(st["headroom"].dbl, 30)
        try Quota.markThrottled("claude", now() + 600, "test")
        XCTAssertEqual(try Quota.providerState("claude")["reason"].s, "throttled")
        for _ in 0..<2 { try DB.x("INSERT INTO steps(provider,started) VALUES('codex',?)", now()) }   // no reading: capped runs per hour
        st = try Quota.providerState("codex")
        XCTAssertFalse(st["eligible"].truthy)
        XCTAssertTrue(st["reason"].s.contains("capped"))
    }
}

/// Work items on different providers run at once, and the app and the scheduler are separate processes: each writer changes its own
/// entry of a stored value and must keep the entries the others store meanwhile.
final class SharedQuotaStateTests: Base {
    private let names = (0..<12).map { "p\($0)" }

    private func atOnce(_ body: @escaping (Int) throws -> Void) {
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            do { try body(i) } catch { XCTFail("\(self.names[i]): \(error)") }
        }
    }

    func testProvidersThrottledAtOnceAreAllRemembered() throws {
        let names = names, until = now() + 600
        atOnce { try Quota.markThrottled(names[$0], until, "test") }
        XCTAssertEqual(try DB.kvGet("throttle").obj.keys.sorted(), names.sorted())      // a lost one would be started again at once
    }

    func testUsageQuestionsAskedAndAnsweredAtOnce() throws {
        let names = names
        atOnce { _ = try Quota.fallback(names[$0], "no login", force: true) }
        XCTAssertEqual(Quota.pendingAsks().obj.keys.sorted(), names.sorted())
        atOnce { try Quota.clearAsk(names[$0]) }
        XCTAssertEqual(Quota.pendingAsks().obj.keys.sorted(), [])                       // an answered question does not come back
    }

    func testKeychainReadsNotedAtOnceAreAllKept() {
        let names = names
        atOnce { DirectUsage.note(names[$0], keychain: "allowed", read: "ok") }
        XCTAssertEqual(DirectUsage.status().obj.keys.sorted(), names.sorted())
    }

    func testFollowUpsFromReviewsThatEndAtOnceAreAllOffered() throws {
        let names = names
        atOnce { try AppState.addFollowUps("demo", $0, [["title": J(names[$0]), "detail": "outside the change"]]) }
        XCTAssertEqual(try DB.kvGet(AppState.followUpKey("demo")).arr.map { $0["title"].s }.sorted(), names.map { "Follow-up: \($0)" }.sorted())
    }
}

/// A plan can change its windows: Codex's paid plans report five hours and a week, its free plan one window of 30 days ("43200m").
final class PlanChangeTests: Base {
    private func codexAnswers(_ windows: String) {
        DirectUsage.keychain = { _ in ("allowed", #"{"tokens":{"access_token":"tok-c","account_id":"acc"}}"#, "") }
        DirectUsage.http = { _, _ in (200, Data(#"{"plan_type":"free","rate_limit":{"allowed":true,"limit_reached":false,\#(windows)}}"#.utf8)) }
    }

    private func spend(_ tokens: Int, ago: Double) throws {
        try DB.x("INSERT INTO steps(provider,started,ended,tokens) VALUES('codex',?,?,?)", now() - ago, now() - ago, "{\"input\":\(tokens),\"output\":0}")
    }

    /// The old plan's last readings stayed "the latest" of their windows. The Usage page showed them, with a reset in the past.
    func testWindowsThatTheProviderNoLongerReportsAreDropped() throws {
        try Quota.record("codex_sub", "five_hour", 24, now() - 90_000, "provider-reported", "test")
        try Quota.record("codex_sub", "seven_day", 21, now() + 300_000, "provider-reported", "test")
        try DB.x("UPDATE quota SET ts=?", now() - 100_000)
        codexAnswers(#""primary_window":{"used_percent":0,"limit_window_seconds":2592000,"reset_after_seconds":2592000}"#)
        XCTAssertNil(DirectUsage.read("codex", auto: true).why)
        XCTAssertEqual(try Quota.latest("codex_sub").keys.sorted(), ["43200m"])
        XCTAssertEqual(try Quota.report().filter { $0["pool"].s == "codex_sub" }.map { $0["win"].s }, ["43200m"])
    }

    /// One answer without a window does not prove that it is gone: work must not start on a week that was nearly used up minutes ago.
    func testAWindowMissingFromOneAnswerIsKeptForNow() throws {
        try Quota.record("codex_sub", "seven_day", 95, now() + 300_000, "provider-reported", "test")
        codexAnswers(#""primary_window":{"used_percent":5,"limit_window_seconds":18000,"reset_after_seconds":18000}"#)
        XCTAssertNil(DirectUsage.read("codex", auto: true).why)
        XCTAssertEqual(try Quota.latest("codex_sub").keys.sorted(), ["five_hour", "seven_day"])
        XCTAssertFalse(try Quota.providerState("codex")["eligible"].truthy)
    }

    /// Without a new reading, everything used since a reset long past counted as this window's use, until the provider was never used again.
    func testAnEstimateCountsOnlyWhatFitsTheWindow() throws {
        try DB.kvSet("quota_factor", ["codex_sub:five_hour": 0.025])                      // % per 1k tokens
        try Quota.record("codex_sub", "five_hour", 24, now() - 40 * 86400, "provider-reported", "test")
        try spend(4_000_000, ago: 30 * 86400)
        try spend(400_000, ago: 3600)
        let row = try XCTUnwrap(Quota.latest("codex_sub")["five_hour"]), estimate = try Quota.effective(row)
        XCTAssertEqual(estimate["used_pct"].dbl, 10)
        XCTAssertEqual(estimate["label"].s, "estimated")
        XCTAssertTrue(estimate["resets_at"].isNull, "a reset in the past is not the next one")
        XCTAssertTrue(try Quota.providerState("codex")["eligible"].truthy)
    }

    /// The owner's part of a plan with one limit for 30 days: there was none, so work could use up the whole month.
    func testTheWeeklyReserveAlsoCoversLongerWindows() throws {
        try Quota.record("codex_sub", "43200m", 89, now() + 86400, "provider-reported", "test")
        XCTAssertEqual(try Quota.providerState("codex")["headroom"].dbl, 1)
        try Quota.record("codex_sub", "43200m", 90, now() + 86400, "provider-reported", "test")
        let state = try Quota.providerState("codex")
        XCTAssertFalse(state["eligible"].truthy)
        XCTAssertTrue(state["reason"].s.hasPrefix("30-day limit"), state["reason"].s)
        try Quota.record("codex_sub", "43200m", 0, now() + 86400, "provider-reported", "test")
        try Quota.record("codex_sub", "60m", 80, now() + 600, "provider-reported", "test")
        XCTAssertFalse(try Quota.providerState("codex")["eligible"].truthy, "a window of an hour keeps the five-hour part")
    }

    func testWindowsInPlainWords() {
        let names = ["five_hour", "seven_day", "43200m", "180m", "45m", "seven_day_opus", "-"].map(Quota.windowName)
        XCTAssertEqual(names, ["5-hour limit", "weekly limit", "30-day limit", "3-hour limit", "45-minute limit", "seven day opus", ""])
    }

    /// The open app stores a reading every five minutes, and nothing removed the old ones.
    func testOldReadingsAreRemoved() throws {
        for (i, days) in [40.0, 8, 6, 0].enumerated() {
            try Quota.record("claude_sub", "five_hour", Double(i), now() + 3600, "provider-reported", "test")
            try DB.x("UPDATE quota SET ts=? WHERE id=(SELECT MAX(id) FROM quota)", now() - days * 86400)
        }
        try Quota.record("claude_sub", "seven_day", 50, now() + 3600, "provider-reported", "test")
        try DB.x("UPDATE quota SET ts=? WHERE win='seven_day'", now() - 40 * 86400)          // the only reading of a window stays, however old
        try Quota.record("claude_sub", "five_hour", 9, now() + 3600, "provider-reported", "test")
        XCTAssertEqual(try DB.q("SELECT used_pct FROM quota WHERE win='five_hour' ORDER BY id").map { $0["used_pct"].dbl }, [2, 3, 9])
        XCTAssertNotNil(try Quota.latest("claude_sub")["seven_day"])
    }
}

final class BugHuntQuotaTests: Base {
    // `studio quota-set claude_sub five_hour inf` was stored; every later AppState.state() then trapped in Int(inf).
    func testManualReadingMustBeFinite() throws {
        XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", .infinity))
        XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", .nan))
        XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", 50, resetsAt: .infinity))
        XCTAssertNoThrow(try Quota.setManual("claude_sub", "five_hour", 50))
    }

    // 1e300 is finite too: it was stored, and every later `studio quota` and state read trapped in Int(1e300).
    func testAManualReadingOutsideItsRangeIsRefused() throws {
        for used in [1e300, -1, 101] { XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", used), "\(used)") }
        for reset in [1e300, -1] { XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", 50, resetsAt: reset), "\(reset)") }
        for args in [["50", "--resets-at", "1e300"], ["50", "--resets-at", "soon"], ["1e300"]] {
            XCTAssertNotEqual(CLI.main(["quota-set", "claude_sub", "five_hour"] + args).code, 0, "\(args)")
        }
        XCTAssertEqual(CLI.main(["quota-set", "claude_sub", "five_hour", "50", "--resets-at", "\(Int(now()) + 60)"]).code, 0)
        XCTAssertEqual(CLI.main(["usage"]).code, 0)
    }
}
