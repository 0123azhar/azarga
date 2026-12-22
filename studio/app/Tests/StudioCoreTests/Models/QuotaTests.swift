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
