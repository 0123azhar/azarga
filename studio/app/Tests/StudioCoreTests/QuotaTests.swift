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

final class BugHuntQuotaTests: Base {
    // `studio quota-set claude_sub five_hour inf` was stored; every later AppState.state() then trapped in Int(inf).
    func testManualReadingMustBeFinite() throws {
        XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", .infinity))
        XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", .nan))
        XCTAssertThrowsError(try Quota.setManual("claude_sub", "five_hour", 50, resetsAt: .infinity))
        XCTAssertNoThrow(try Quota.setManual("claude_sub", "five_hour", 50))
    }
}
