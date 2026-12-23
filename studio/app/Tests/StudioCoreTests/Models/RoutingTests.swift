// Experts routing: specialists, persisted routes, policy, tiers and token profiles.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class RouterTests: Base {
    func testPickSpecialist() throws {
        XCTAssertEqual(try Experts.pickSpecialist("research", "app", ["ios"]).0, "market_research")
        XCTAssertEqual(try Experts.pickSpecialist("build", "game", ["ios"]).0, "game_development")
        XCTAssertEqual(try Experts.pickSpecialist("build", "app", ["ios"]).0, "apple_engineering")
        XCTAssertThrowsError(try Experts.pickSpecialist("juggle", "app", []))
    }

    func testRoutePersistedAndAvoidProvider() throws {
        let w = try project()
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 10)
        let r = try XCTUnwrap(Experts.route(w, "qa", "qa", avoidProvider: "claude").0)
        XCTAssertEqual(r["specialist"].s, "qa_debug"); XCTAssertEqual(r["provider"].s, "codex")
        let row = try DB.one("SELECT * FROM routing WHERE id=?", r["id"])!
        XCTAssertEqual(JSON.parse(row["inputs"].str)!["avoid_provider"].s, "claude")
        XCTAssertTrue(row["reason"].s.contains("independent of claude"))
        try Experts.outcome(r["id"].int, "verified", "ok")
        let s = try Experts.stats("qa_debug", "codex")
        XCTAssertEqual(s.0, 1); XCTAssertEqual(s.1, 1)
    }

    func testNoProviderPersisted() throws {
        let w = try project()
        for p in ["claude", "codex"] { try Quota.markThrottled(p, now() + 600, "test") }
        let (r, extra) = try Experts.route(w, "plan", "plan")
        XCTAssertNil(r)
        XCTAssertEqual(try DB.one("SELECT outcome FROM routing WHERE id=?", extra["id"])!["outcome"].s, "no-provider")
    }

    func testLearnedRoutingIgnoresUnrelatedBuckets() throws {
        try Config.set("learn.routing.min_samples", 4)
        try Config.set("learn.routing.min_support", 3)
        let w = try project()
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 60)
        let baseline = try XCTUnwrap(Experts.route(w, "build", "build").0)
        let unrelated: JSON = ["kind": "qa", "risk": "high", "platforms": ["macos"]]
        for (provider, outcome) in [("claude", "verified"), ("codex", "rejected")] {
            for _ in 0..<4 {
                try DB.x("INSERT INTO routing(ts,work_id,project,node,inputs,specialist,provider,model,reason,scores,outcome) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                         now(), w, "demo", "qa", unrelated.dump(), "qa_debug", provider, "unrelated-\(provider)", "seed", "{}", outcome)
            }
        }
        let routed = try XCTUnwrap(Experts.route(w, "build", "build").0)
        XCTAssertEqual(routed["provider"].s, baseline["provider"].s)
        XCTAssertEqual(routed["tier"].s, baseline["tier"].s)
        let row = try XCTUnwrap(DB.one("SELECT inputs FROM routing WHERE id=?", routed["id"]))
        let inputs = try XCTUnwrap(JSON.parse(row["inputs"].s))
        XCTAssertTrue(inputs["learned"].obj.isEmpty)
        XCTAssertEqual(inputs["learned_support"][routed["provider"].s].int, 0)
        XCTAssertFalse(routed["reason"].s.contains("learned P(verified)"))
    }
}

/// Owner decision 2026-11-14: Codex only for the second-opinion (decide) and QA steps.
final class RoutingPolicyTests: Base {
    var w = 0
    let only = "codex: policy allows it only for decide, qa"

    override func setUpWithError() throws {
        try super.setUpWithError()
        try Config.set("routing.provider_nodes", ["codex": ["decide", "qa"]])
        w = try project()
        try fresh("claude_sub", 70)                  // codex has far more headroom, so only policy keeps it off other steps
        try fresh("codex_sub", 5)
    }

    func testCodexKeptToDecideAndQa() throws {
        for (node, kind) in [("research:0", "research"), ("plan", "plan"), ("build", "build"), ("debug", "debug"), ("package", "release")] {
            let r = try XCTUnwrap(Experts.route(w, node, kind).0, node)
            XCTAssertEqual(r["provider"].s, "claude", node)
            XCTAssertTrue(r["reason"].s.contains(only), node)
        }
        XCTAssertEqual(try Experts.route(w, "decide", "review", avoidProvider: "claude").0?["provider"].s, "codex")
        XCTAssertEqual(try Experts.route(w, "qa", "qa", avoidProvider: "claude").0?["provider"].s, "codex")
    }

    func testNoFallbackToCodexWhenClaudeUnavailable() throws {
        try Quota.markThrottled("claude", now() + 600, "test")
        let (r, extra) = try Experts.route(w, "build", "build")
        XCTAssertNil(r)
        XCTAssertTrue(extra["skipped"].strings.joined(separator: "; ").contains(only))
    }

    func testTierOverride() throws {
        try Config.set("routing.tiers", ["market_research": "cheap"])
        let r = try XCTUnwrap(Experts.route(w, "research:0", "research").0)
        XCTAssertEqual(r["tier"].s, "cheap"); XCTAssertEqual(r["model"].s, "haiku")
        let inputs = JSON.parse(try DB.one("SELECT inputs FROM routing WHERE id=?", r["id"])!["inputs"].str)!
        XCTAssertEqual(inputs["policy_nodes"], ["codex": ["decide", "qa"]])
    }

    func testTokenProfiles() throws {
        XCTAssertEqual(Models.profile(), "balanced")              // shipped defaults are the balanced profile
        try Models.setProfile("efficiency")
        XCTAssertEqual(Models.profile(), "efficiency")
        XCTAssertEqual(Config.get("effort.deep").s, "medium")
        XCTAssertEqual(Config.get("lessons.k").int, 1)
        try Models.setTierEffort("deep", "max")
        XCTAssertEqual(Models.state()["profile"].s, "")           // hand-tuned: custom
        try Models.setProfile("performance")
        XCTAssertEqual(Models.state()["profile"].s, "performance")
        XCTAssertThrowsError(try Models.setProfile("turbo"))
    }

    /// A profile sets every built-in specialist's tier and replaces model and effort pinned everywhere; provider and scoped choices stay.
    func testTokenProfilesTuneSpecialists() throws {
        func tier(_ n: String) -> String { Models.state()["specialists"].arr.first { $0["name"].s == n }!["tier"].s }
        XCTAssertEqual(["market_research", "product_planning", "apple_engineering", "qa_debug", "app_store_release"].map(tier),
                       ["cheap", "standard", "standard", "standard", "cheap"])                    // shipped = balanced
        try Models.setProfile("efficiency")
        XCTAssertEqual(["product_planning", "game_development", "qa_debug"].map(tier), ["cheap", "standard", "cheap"])
        try Models.setProfile("performance")
        XCTAssertEqual(["market_research", "product_planning", "software_engineering", "qa_debug"].map(tier), ["standard", "deep", "deep", "standard"])
        let p = Providers.names()[0], model = Models.known(p)[0]
        try Models.setSpecialist("qa_debug", provider: p, model: model, effort: nil)
        XCTAssertEqual(Models.profile(), "")                                                       // a pinned model is hand tuning
        try Models.setProfile("balanced")
        XCTAssertEqual(Models.profile(), "balanced")
        XCTAssertEqual(Config.get("routing.specialists")["qa_debug"], ["provider": J(p)])
        try Models.setSpecialist("qa_debug", provider: nil, model: nil, effort: nil)
        try Config.set("routing.tiers.qa_debug", "deep")
        XCTAssertEqual(Models.profile(), "")                                                       // so is a tier set by hand
    }

}
