// DirectUsage: Keychain, consent and Codex limit readings (no real Keychain or network).
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class DirectUsageTests: Base {
    var calls: [String] = []
    // Reset times relative to now, so the windows never expire under the test.
    let fiveHourReset = Int(Date().timeIntervalSince1970) + 7200
    func iso(_ t: Int) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(t))) }

    func login(claude: Bool = true, codexStatus: String = "allowed") {
        DirectUsage.keychain = { svc in
            if svc == "Claude Code-credentials" {
                return claude ? ("allowed", #"{"claudeAiOauth":{"accessToken":"sk-a","expiresAt":9999999999999,"subscriptionType":"max"}}"#, "") : ("denied", nil, "User canceled")
            }
            return codexStatus == "allowed" ? ("allowed", #"{"tokens":{"access_token":"tok-c","account_id":"acc"}}"#, "") : (codexStatus, nil, "")
        }
        DirectUsage.http = { [unowned self] url, h in
            calls.append(url)
            if url.contains("anthropic") {
                XCTAssertEqual(h["Authorization"], "Bearer sk-a")
                return (200, Data(#"{"five_hour":{"utilization":2.0,"resets_at":"\#(iso(fiveHourReset))"},"seven_day":{"utilization":31,"resets_at":"\#(iso(fiveHourReset + 3 * 86400))"},"seven_day_opus":null}"#.utf8))
            }
            XCTAssertEqual(h["ChatGPT-Account-Id"], "acc")
            return (200, Data(#"{"plan_type":"plus","rate_limit":{"allowed":true,"limit_reached":false,"primary_window":{"used_percent":7,"limit_window_seconds":18000,"reset_at":\#(fiveHourReset + 3600)},"secondary_window":{"used_percent":40,"limit_window_seconds":604800,"reset_after_seconds":3600}}}"#.utf8))
        }
    }

    func testKeychainReadsBothWithoutTokens() throws {
        login()
        let r = try Quota.refresh(force: true)
        XCTAssertEqual(r["claude"].s, "keychain"); XCTAssertEqual(r["codex"].s, "keychain")
        let c = try Quota.latest("claude_sub")
        XCTAssertEqual(c["five_hour"]?["used_pct"].dbl, 2); XCTAssertEqual(c["seven_day"]?["used_pct"].dbl, 31)
        XCTAssertEqual(c["five_hour"]?["resets_at"].dbl, Double(fiveHourReset)); XCTAssertEqual(c["five_hour"]?["plan"].s, "max")
        let x = try Quota.latest("codex_sub")
        XCTAssertEqual(x["five_hour"]?["used_pct"].dbl, 7); XCTAssertEqual(x["seven_day"]?["used_pct"].dbl, 40)
        XCTAssertEqual(try Quota.providerState("claude")["label"].s, "provider-reported")
        XCTAssertEqual(DirectUsage.status()["claude"]["keychain"].s, "allowed")
        XCTAssertEqual(DirectUsage.status()["codex"]["read"].s, "ok")
        XCTAssertTrue(Quota.pendingAsks().obj.isEmpty)
        XCTAssertFalse(try DB.kvGet("keychain").dump().contains("sk-a"))          // tokens are never stored
    }

    func testDeniedAsksAndRemembersChoice() throws {
        login(claude: false, codexStatus: "not found")
        DirectUsage.codexFile = { #"{"tokens":{"access_token":"tok-c","account_id":"acc"}}"# }   // Codex falls back to its file login
        var r = try Quota.refresh(force: true)
        XCTAssertEqual(r["claude"].s, "asked"); XCTAssertEqual(r["codex"].s, "keychain")
        XCTAssertEqual(DirectUsage.status()["codex"]["source"].s, "~/.codex/auth.json")
        XCTAssertEqual(DirectUsage.status()["claude"]["keychain"].s, "denied")
        XCTAssertTrue(Quota.pendingAsks()["claude"]["why"].s.contains("denied"))
        XCTAssertTrue(try DB.q("SELECT * FROM audit WHERE event='keychain.status'").count >= 2)
        // a denied prompt is not raised again automatically
        var asked = 0
        DirectUsage.keychain = { _ in asked += 1; return ("denied", nil, "") }
        _ = DirectUsage.read("claude", auto: true)
        XCTAssertEqual(asked, 0)
        // never: no question, no probe
        try Quota.answerFallback("claude", "never")
        XCTAssertTrue(Quota.pendingAsks().obj.isEmpty)
        r = try Quota.refresh(force: true)
        XCTAssertEqual(r["claude"].s, "off"); XCTAssertTrue(Quota.pendingAsks().obj.isEmpty)
        // later: the automatic refresh does not ask again while snoozed, Refresh does
        try Quota.answerFallback("claude", "ask")
        try Quota.answerFallback("claude", "later")
        _ = try Quota.refresh()
        XCTAssertTrue(Quota.pendingAsks()["claude"].isNull)
        _ = try Quota.refresh(force: true)
        XCTAssertFalse(Quota.pendingAsks()["claude"].isNull)
        XCTAssertThrowsError(try Quota.answerFallback("gemini", "once"))
        XCTAssertEqual(Quota.fallbackMode("claude"), "ask")
    }

    /// A company may want nobody to open these sign-ins but the tools they belong to. Then neither the Keychain nor Codex's file is read, and nothing is sent.
    func testSwitchedOffNoSignInIsOpened() throws {
        login()
        var opened = 0
        let real = DirectUsage.keychain
        DirectUsage.keychain = { opened += 1; return real($0) }
        DirectUsage.codexFile = { opened += 1; return nil }
        try Components.set("usage_sign_in", on: false)
        var r = try Quota.refresh(force: true)
        XCTAssertEqual(opened, 0); XCTAssertEqual(calls, [])
        XCTAssertEqual(r["claude"].s, "asked"); XCTAssertEqual(r["codex"].s, "asked")          // the other way of reading stays the owner's choice
        XCTAssertTrue(Quota.pendingAsks()["claude"]["why"].s.contains("switched off"), Quota.pendingAsks().dump())
        XCTAssertEqual(DirectUsage.status()["claude"]["keychain"].s, "off")
        for p in ["claude", "codex"] { try Quota.answerFallback(p, "never") }
        r = try Quota.refresh(force: true)
        XCTAssertEqual(r["claude"].s, "off"); XCTAssertEqual(r["codex"].s, "off"); XCTAssertTrue(Quota.pendingAsks().obj.isEmpty)
        try Components.set("usage_sign_in", on: true)
        r = try Quota.refresh(force: true)
        XCTAssertEqual(r["claude"].s, "keychain"); XCTAssertEqual(DirectUsage.status()["claude"]["keychain"].s, "allowed")
    }

    func testCodexLimitReachedThrottles() throws {
        login()
        DirectUsage.http = { _, _ in (200, Data(#"{"rate_limit":{"allowed":false,"limit_reached":true,"primary_window":{"used_percent":100,"limit_window_seconds":18000,"reset_at":4102444800}}}"#.utf8)) }
        let r = DirectUsage.read("codex", auto: false)
        XCTAssertNil(r.why)
        XCTAssertEqual(r.snap?["throttled_until"].dbl, 4102444800)
        XCTAssertEqual(try Quota.throttledUntil("codex"), 4102444800)
    }
}
