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
        XCTAssertTrue(try DB.kvGet(AppState.followUpKey(slug))[0]["detail"].s.contains("design, character, craft, use: no score"), "somebody still has to look")
        XCTAssertTrue(Activity.tail(w).contains("the look was not judged"), Activity.tail(w))
    }

    // Work was called unfinished at "craft 3 of 5", because nobody had seen its editor in dark mode. No repair can settle that.
    func testWhatWasNotSeenIsSaidAndSavedAndCostsNoPoints() throws {
        let look = scores(5, 4, 4, 5).arr.map { e in
            var e = e
            if e["mark"].s == "craft" { e["missed"] = "the editor in dark mode: the Mac's screen was locked" }
            return e
        }
        let (w, s) = try review("feature", look: .array(look))
        XCTAssertEqual(s["qa"]["passed"], .bool(true))
        XCTAssertTrue(Activity.tail(w).contains("What nobody saw: craft: the editor in dark mode"), Activity.tail(w))
        let saved = try DB.kvGet(AppState.followUpKey(slug)).arr
        XCTAssertEqual(saved.map { $0["title"].s }, ["Follow-up: Look at what the review of work \(w) did not see"])
        XCTAssertTrue(saved[0]["detail"].s.contains("craft: the editor in dark mode"), saved[0].dump())
        let offered = try XCTUnwrap(AppState.suggestions(slug, "").first { $0["title"].s == saved[0]["title"].s })
        XCTAssertEqual(offered["kind"], "qa", "a fix would find nothing to repair, and nobody judges its look")
        XCTAssertTrue(Look.review(p).contains("`missed`") && Look.review(p).contains("never lowers a score"))
    }

    /// A second review that could not open the app left the mark out, and that cleared the finding.
    func testAMarkThatFailedStaysFailedUntilSomebodySeesTheRepair() {
        let before = scores(2, 4, 4, 5), left: JSON = ["look": .array(scores(5, 4, 4, 5).arr.filter { $0["mark"].s != "design" })]
        let now = Look.scores(left, before: before)
        XCTAssertEqual(now.arr.map { $0["mark"].s + $0["score"].s }, ["design2", "character4", "craft4", "use5"])
        XCTAssertEqual(Look.findings(["look": now]).map { $0["title"].s }, ["The look: design is below its pass mark"])
        XCTAssertTrue(Look.findings(["look": now])[0]["detail"].s.contains("Not seen: nobody has seen it since the repair"))
        XCTAssertEqual(Look.scores(["look": scores(5, 4, 4, 5)], before: before), scores(5, 4, 4, 5), "seen again: the new score counts")
        XCTAssertEqual(Look.scores(left, before: scores(5, 4, 4, 5)).arr.count, 3, "one that had passed is just not judged")
    }

    func testAMacAppIsJudgedAsTheMacShowsIt() {
        XCTAssertFalse(Look.review(["platforms": ["macos-appstore"]]).contains("ui_view with appearance"), "no tool can show that")
        XCTAssertTrue(Look.review(["platforms": ["ios", "macos-appstore"]]).contains("ui_view with appearance"))
    }

    func testFixesAndWorkWithoutAScreenAreNotJudged() throws {
        XCTAssertEqual(try review("fix", look: scores(1, 1, 1, 1)).state["qa"]["passed"], .bool(true))
        XCTAssertEqual(try review("feature", look: scores(1, 1, 1, 1), screen: "struct Clock { let now: Date }").state["qa"]["passed"], .bool(true))
    }

    func testWhoMakesAPictureIsAskedToLookAtIt() {
        let icon = "App/Assets.xcassets/AppIcon.appiconset/icon.png", phone: JSON = ["platforms": ["ios"]], tool: JSON = ["platforms": ["python"], "policy": ["checks": [["name": "unit", "cmd": ["true"]]]]]
        for p in [phone, tool] { XCTAssertTrue(Look.brief(["kind": "feature"], p).contains("image_view"), p.dump()) }
        XCTAssertFalse(Look.brief(["kind": "feature"], tool).contains("IF YOU CHANGE A SCREEN"))
        let one = Look.pictures(["kind": "feature"], phone, files: ["App/Home.swift", icon])
        XCTAssertTrue(one.contains("changed \(icon). Look") && one.contains("ui_key home") && one.contains("tinted ones only as files"), one)
        XCTAssertTrue(Look.pictures(["kind": "feature"], phone, files: (1...6).map { "App/art\($0).PNG" }).contains("6 image files (App/art1.PNG, App/art2.PNG, App/art3.PNG, App/art4.PNG, …)"))
        for p in [tool, ["platforms": ["macos-appstore"]] as JSON] {
            let text = Look.pictures(["kind": "feature"], p, files: [icon])
            XCTAssertTrue(text.contains("image_view") && !text.contains("Home Screen"), "it has none: \(text)")
        }
        for (kind, file) in [("fix", icon), ("feature", "App/Home.swift"), ("feature", "Tests/Fixtures/a.png")] { XCTAssertEqual(Look.pictures(["kind": J(kind)], phone, files: [file]), "", file) }
    }

    /// An icon that only the repair added was in no report of the builder.
    func testTheReviewerHearsOfPicturesByWhatHasChanged() throws {
        let wd = p["workdir"].s, base = Git.head(wd)
        func add(_ rel: String?, dropping old: String? = nil) throws -> String {
            if let rel { try Files.write(Files.join(wd, rel), rel) }
            if let old { try FileManager.default.removeItem(atPath: Files.join(wd, old)) }
            return try XCTUnwrap(try Git.commit(wd, "chore: pictures", trailers: []))
        }
        let first = try add("App/a.png"), second = try add("App/b.png"), third = try add(nil, dropping: "App/a.png")
        XCTAssertEqual(Workflow.toReview(["base": J(base)], p, since: nil), ["App/b.png"], "one that is gone cannot be looked at")
        XCTAssertEqual(Workflow.toReview(["base": J(base)], p, since: first), ["App/b.png"])
        XCTAssertEqual(Workflow.toReview(["base": J(base)], p, since: second), [])
        XCTAssertEqual(Workflow.toReview(["reopened": true], p, since: nil), [], "a review without a change of its own")
        XCTAssertEqual(Workflow.toReview(["base": J(second)], p, since: nil), []); XCTAssertNotEqual(third, second)
    }

    func testTheBuilderKnowsTheMarksTheReviewerUses() {
        let feature: JSON = ["kind": "feature"]
        for m in Look.marks {
            XCTAssertTrue(Look.brief(feature, p).contains("\(m.id) (pass \(m.pass)): \(m.asks)"))
            XCTAssertTrue(Look.review(p).contains("\(m.id) (pass \(m.pass)): \(m.asks)"))
        }
        XCTAssertEqual(Look.brief(["kind": "fix"], p), "")
    }
}
