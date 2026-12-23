@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class AdaptiveTests: Base {
    func testShadowRouteCapturesRedactedKnobsAndCandidates() throws {
        let w = try project()
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 10)
        _ = try XCTUnwrap(Experts.route(w, "build", "build").0)
        let feature = try XCTUnwrap(DB.one("SELECT features, stage, redacted FROM decision_features WHERE work_id=?", w))
        let vector = try XCTUnwrap(JSON.parse(feature["features"].s))
        XCTAssertEqual(feature["stage"].s, "S3.route")
        XCTAssertEqual(feature["redacted"].int, 1)
        XCTAssertEqual(vector["knob.adaptive.max_rows"].int, 10000)
        XCTAssertFalse(vector.dump().contains("gpt-5.6"), "model strings must be digested in training data")
        let candidates = try DB.q("SELECT action, shadow, selected, route_id FROM decision_predictions WHERE feature_id IN (SELECT id FROM decision_features WHERE work_id=?)", w)
        XCTAssertFalse(candidates.isEmpty)
        XCTAssertTrue(candidates.allSatisfy { $0["shadow"].truthy })
        XCTAssertEqual(candidates.filter { $0["selected"].truthy }.count, 1)
        let route = try XCTUnwrap(DB.one("SELECT id FROM routing WHERE work_id=? ORDER BY id DESC", w))
        try Experts.outcome(route["id"].int, "verified")
        XCTAssertEqual(try DB.one("SELECT outcome FROM decision_predictions WHERE route_id=? AND selected=1", route["id"])?["outcome"].s, "verified")
        let other = try DB.q("SELECT outcome FROM decision_predictions WHERE route_id=? AND selected=0", route["id"])
        XCTAssertFalse(other.isEmpty)
        XCTAssertTrue(other.allSatisfy { $0["outcome"].s == "pending" })
        XCTAssertEqual(Adaptive.status()["mode"].s, "shadow")
    }

    func testNeedsModelRefreshesWhenLabelChanges() throws {
        let text = "Pairing with the heart-rate strap survives a relaunch"
        Learn.label(text, device: true, owner: false, weight: 1, source: "device")
        let before = try XCTUnwrap(Learn.needs(text)).device
        Learn.label(text, device: false, owner: false, weight: 1, source: "device")
        let after = try XCTUnwrap(Learn.needs(text)).device
        XCTAssertLessThan(after, before)
    }

    func testRoutingModelRefreshesWhenOutcomesSwap() throws {
        try Config.set("learn.routing.min_samples", 2)
        let work = try project()
        for (provider, outcome) in [("first", "verified"), ("second", "failed")] {
            try DB.x("INSERT INTO routing(work_id,provider,model,specialist,node,inputs,outcome) VALUES(?,?,?,?,?,?,?)",
                     work, provider, "model", "developer", "build", "{}", outcome)
        }
        let features = Learn.routeFeatures(provider: "first", model: "model", specialist: "developer", step: "build", kind: "", risk: "", platforms: [])
        let before = try XCTUnwrap(Learn.routeModel()).p(features)
        try DB.x("UPDATE routing SET outcome=CASE provider WHEN 'first' THEN 'failed' ELSE 'verified' END WHERE work_id=?", work)
        let after = try XCTUnwrap(Learn.routeModel()).p(features)
        XCTAssertLessThan(after, before)
    }

    func testMigrationClearsUnselectedHistoricalOutcomes() throws {
        try DB.x("INSERT INTO decision_predictions(selected,outcome) VALUES(0,'verified'),(1,'verified')")
        try DB.x("DELETE FROM kv WHERE key='adaptive_selected_labels_v1'")
        let connection = try Conn(path: Config.dbPath())
        withExtendedLifetime(connection) {
            let rows = try? DB.q("SELECT selected,outcome FROM decision_predictions ORDER BY id")
            XCTAssertEqual(rows?.map { $0["outcome"].s }, ["pending", "verified"])
        }
    }

    func testCriterionLabelsAreCommitBoundAndDoNotStoreText() throws {
        let w = try project()
        let work = try XCTUnwrap(DB.work(w)), project = try XCTUnwrap(DB.project("demo"))
        let ledger: JSON = ["candidate": "abc123", "items": [["id": "AC1", "criterion": "A private acceptance sentence", "status": "proven",
            "proof": ["automated": "#1 test", "real-device": "", "owner": ""], "why": ["real-device": "rule"], "missing": []]]]
        try Adaptive.recordLedger(ledger, work: work, project: project)
        let row = try XCTUnwrap(DB.one("SELECT commit_sha, criterion_hash, evidence FROM criterion_outcomes WHERE work_id=?", w))
        XCTAssertEqual(row["commit_sha"].s, "abc123")
        XCTAssertEqual(row["criterion_hash"].s, sha256Hex("A private acceptance sentence").cut(16))
        XCTAssertFalse(row["evidence"].s.contains("private acceptance"))
    }
}
