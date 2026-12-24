@_spi(Internal) import SwilChainCore
@testable import StudioCore
import XCTest

/// Reviews called every screen good. Now each mark gets a score with what was seen, and one below its pass mark fails the work.
final class LookTests: WorkflowBase {
    private func scores(_ design: Int, _ character: Int, _ craft: Int, _ use: Int) -> JSON {
        let given: [(String, Int)] = [("design", design), ("character", character), ("craft", craft), ("use", use)]
        return .array(given.map { mark, score in ["mark": J(mark), "score": J(String(score)), "seen": J("Home: " + mark)] })
    }

    private func review(_ kind: String, look: JSON, screen: String = "struct Home: View { }") throws -> (w: Int, state: JSON) {
        try Files.write(Files.join(p["workdir"].s, "App/Home.swift"), screen)
        let data: JSON = ["build": ["files_changed": ["App/Home.swift"]], "fix": ["files_changed": ["App/Home.swift"]],
                          "qa": ["verdict": "pass", "findings": [], "look": look], "debug": ["files_changed": ["App/Home.swift"], "fix_summary": "f"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": data], "codex": ["used_pct": 30, "data": data]])
        let w = try Projects.enqueue(slug, kind, "Calmer home \(randomHex(3))")
        _ = try? Workflow.run(w)
        return (w, JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)?["state"].s ?? "") ?? .null)
    }

    func testOneScoreBelowItsMarkFailsTheWorkWhateverTheVerdict() throws {
        let (w, s) = try review("feature", look: scores(5, 4, 3, 5))
        XCTAssertEqual(s["qa"]["passed"], .bool(false))
        XCTAssertEqual(s["qa"]["findings"].arr.map { $0["title"].s }, ["The look: craft is below its pass mark"])
        XCTAssertTrue(s["qa"]["findings"][0]["detail"].s.contains("Seen: Home: craft"))
        XCTAssertTrue(Activity.tail(w).contains("design 5/4, character 4/3, craft 3/4, use 5/4"), Activity.tail(w))
        XCTAssertGreaterThan(s["debug_round"].int, 0, "nobody was asked to repair it")
    }

    func testScoresAtTheirMarksPass() throws {
        let s = try review("feature", look: scores(4, 3, 4, 4)).state
        XCTAssertEqual(s["qa"]["passed"], .bool(true))
    }

    func testAScreenNobodyCouldOpenIsSaidAndNotInvented() throws {
        let (w, s) = try review("feature", look: [])
        XCTAssertEqual(s["qa"]["passed"], .bool(true))
        XCTAssertTrue(Activity.tail(w).contains("the look was not judged"), Activity.tail(w))
    }

    func testFixesAndWorkWithoutAScreenAreNotJudged() throws {
        XCTAssertEqual(try review("fix", look: scores(1, 1, 1, 1)).state["qa"]["passed"], .bool(true))
        XCTAssertEqual(try review("feature", look: scores(1, 1, 1, 1), screen: "struct Clock { let now: Date }").state["qa"]["passed"], .bool(true))
    }

    func testTheBuilderKnowsTheMarksTheReviewerUses() {
        let feature: JSON = ["kind": "feature"]
        for m in Look.marks {
            XCTAssertTrue(Look.brief(feature, p).contains("\(m.id) (pass \(m.pass)): \(m.asks)"))
            XCTAssertTrue(Look.review.contains("\(m.id) (pass \(m.pass)): \(m.asks)"))
        }
        XCTAssertEqual(Look.brief(["kind": "fix"], p), "")
    }
}
