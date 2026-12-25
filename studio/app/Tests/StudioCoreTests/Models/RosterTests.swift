// The crew as the window shows it: where the next run would go, how runs have held up, what a limit would have meant.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class RosterTests: Base {
    private func ran(_ work: Int, _ node: String, _ who: String, _ model: String, _ outcome: String, _ detail: String = "", provider: String = "claude", inputs: JSON = [:]) throws {
        try DB.x("INSERT INTO routing(ts,work_id,project,node,inputs,specialist,provider,model,reason,scores,outcome,outcome_detail) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                 now(), work, "demo", node, inputs.dump(), who, provider, model, "seed", "{}", outcome, detail)
    }
    private func step(_ work: Int, _ node: String, _ who: String, _ model: String, fresh: Int, minutes: Double, state: String = "done") throws {
        let t = now()
        try DB.x("INSERT INTO steps(work_id,project,node,role,provider,model,effort,state,started,ended,tokens,key) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                 work, "demo", node, who, "claude", model, "medium", state, t - minutes * 60, state == "done" ? t : nil,
                 state == "done" ? (["input": .int(fresh - 10), "output": 10, "cached": 5000] as JSON).dump() : nil, "\(node):0")
    }
    private func member(_ name: String, app: String = "", os: String = "") throws -> JSON {
        try XCTUnwrap(Roster.crew(app: app, os: os).first { $0["name"].s == name })
    }

    func testThePreviewWritesNothingAndIsWhatTheRouterThenDoes() throws {
        let w = try project()
        try fresh("claude_sub", 60); try fresh("codex_sub", 10)
        for _ in 0..<3 { try ran(w, "build", "apple_engineering", "gpt", "rejected", provider: "codex") }
        let before = try DB.one("SELECT (SELECT COUNT(*) FROM routing) r, (SELECT COUNT(*) FROM audit) a, (SELECT COUNT(*) FROM decision_features) f")!
        let next = try member("apple_engineering", app: "demo")["next"]
        XCTAssertEqual(try DB.one("SELECT (SELECT COUNT(*) FROM routing) r, (SELECT COUNT(*) FROM audit) a, (SELECT COUNT(*) FROM decision_features) f")!, before)
        let real = try XCTUnwrap(Experts.route(w, "build", "build").0)
        for k in ["provider", "model", "tier", "effort"] { XCTAssertEqual(next[k].s, real[k].s, k) }
        XCTAssertEqual(next["why"].s, real["reason"].s)
        XCTAssertEqual(Set(next["candidates"].arr.map { $0["provider"].s }), ["claude", "codex"])
        let codex = try XCTUnwrap(next["candidates"].arr.first { $0["provider"].s == "codex" })
        XCTAssertEqual([codex["held"].int, codex["decided"].int], [0, 3])
    }

    /// One report reads the history once for all specialists, and must still say what the router says with its own reading.
    func testThePreviewKnowsWhatTheRouterHasLearned() throws {
        let w = try project()
        try fresh("claude_sub", 10); try fresh("codex_sub", 10)
        try Config.set("learn.routing", ["enabled": true, "min_samples": 4, "min_support": 2])
        let model = Models.model("claude", "standard", Models.Choice())
        for o in ["verified", "rejected", "rejected", "rejected", "rejected"] { try ran(w, "build", "apple_engineering", model, o, inputs: ["kind": "build", "risk": "low", "platforms": ["ios"]]) }
        XCTAssertNotNil(Learn.routeModel())
        let next = try member("apple_engineering", app: "demo")["next"]
        XCTAssertTrue(next["candidates"].arr.contains { !$0["learned"].isNull }, next.dump())
        XCTAssertEqual(next["why"].s, try XCTUnwrap(Experts.route(w, "build", "build").0)["reason"].s)
    }

    func testAProviderWithoutRoomIsNamedWithItsReason() throws {
        try project()
        try fresh("claude_sub", 10); try Quota.markThrottled("codex", now() + 600, "test")
        let next = try member("apple_engineering", app: "demo")["next"]
        XCTAssertEqual(next["provider"].s, "claude")
        XCTAssertEqual(next["skipped"].arr.map { $0["provider"].s }, ["codex"])
        XCTAssertEqual(next["skipped"].arr.first?["why"].s, "throttled")
        try Quota.markThrottled("claude", now() + 900, "test")
        let none = try member("apple_engineering", app: "demo")["next"]
        XCTAssertEqual(none["provider"].s, "", "nobody can take it")
        XCTAssertEqual(none["until"].dbl, now() + 600, accuracy: 5, "the first provider that comes back")
        XCTAssertEqual(none["then"]["provider"].s, "codex", "and what it will be then")
        XCTAssertEqual(none["then"]["model"].s, Models.model("codex", "standard", Models.Choice()))
        XCTAssertFalse(none["then"]["effort"].s.isEmpty)
    }

    func testAProviderThatTheAppDoesNotAllowDoesNotComeBack() throws {
        try project()
        try DB.x("UPDATE projects SET policy=? WHERE slug='demo'", "{\"providers\": [\"claude\"]}")
        try Quota.markThrottled("codex", now() + 60, "test"); try Quota.markThrottled("claude", now() + 900, "test")
        let next = try member("apple_engineering", app: "demo")["next"]
        XCTAssertEqual(next["then"]["provider"].s, "claude")
        XCTAssertEqual(next["until"].dbl, now() + 900, accuracy: 5)
    }

    func testTheReviewerIsSomebodyElseThanTheBuilder() throws {
        try project()
        try fresh("claude_sub", 10); try fresh("codex_sub", 20)
        let builder = try member("apple_engineering", app: "demo")["next"]["provider"].s
        XCTAssertNotEqual(try member("qa_debug", app: "demo")["next"]["provider"].s, builder)
    }

    /// The builder's provider has no room, and the reviewer's has: only that one may review, and it avoids nobody without a name.
    func testAReviewerWithoutAnAuthorAvoidsNobody() throws {
        try project()
        try fresh("claude_sub", 10); try Quota.markThrottled("codex", now() + 600, "test")
        try Config.set("failover.enabled", false)
        try Models.setSpecialist("apple_engineering", provider: "codex", model: nil, effort: nil)
        let build = try member("apple_engineering", app: "demo")["next"], review = try member("qa_debug", app: "demo")["next"]
        XCTAssertEqual([build["provider"].s, build["then"]["provider"].s], ["", "codex"])
        XCTAssertFalse(build["failover"].truthy, "it waits, nobody stands in")
        XCTAssertEqual(review["provider"].s, "claude")
        XCTAssertTrue(review["why"].s.contains("independent of codex;") || review["why"].s.hasSuffix("independent of codex"), "the one that will build it: \(review["why"].s)")
    }

    func testAStandInIsNamedAsOne() throws {
        try project()
        try fresh("claude_sub", 10); try Quota.markThrottled("codex", now() + 600, "test")
        try Models.setSpecialist("apple_engineering", provider: "codex", model: nil, effort: nil)
        let next = try member("apple_engineering", app: "demo")["next"]
        XCTAssertEqual(next["provider"].s, "claude")
        XCTAssertTrue(next["failover"].truthy)
    }

    func testAChoiceNamesWhereItWasMade() throws {
        try project()
        try fresh("claude_sub", 10); try fresh("codex_sub", 10)
        try Models.setSpecialist("qa_debug", provider: "codex", model: nil, effort: "high", app: "demo", os: "ios")
        let here = try member("qa_debug", app: "demo", os: "ios")["next"]
        XCTAssertEqual([here["provider"].s, here["effort"].s], ["codex", "high"])
        XCTAssertTrue(here["source"].s.contains("this app on ios"), here["source"].s)
        XCTAssertEqual(try member("qa_debug")["next"]["source"].s, "", "elsewhere the profile decides")
    }

    func testOnlyThoseWhoWorkOnTheAppServeIt() throws {
        try project()
        let serving = try Roster.crew(app: "demo").filter { $0["serves"].truthy }.map { $0["name"].s }
        XCTAssertEqual(serving, ["market_research", "product_planning", "apple_engineering", "qa_debug", "app_store_release"], "in the order of the pipeline")
        try project("chess", kind: "game")
        XCTAssertTrue(try member("game_development")["serves"].truthy, "everywhere: whoever works on any of the apps")
        XCTAssertFalse(try member("software_engineering")["serves"].truthy)
    }

    func testARecordCountsWhatHeldAndReviewsByTheirVerdict() throws {
        let w = try project()
        for o in ["verified", "verified", "rejected", "failed", "pending", "no-provider"] { try ran(w, "build", "apple_engineering", "sonnet", o) }
        for (v, n) in [("pass", 2), ("fail", 3)] { for _ in 0..<n { try ran(w, "qa", "qa_debug", "sonnet", "verified", v) } }
        for (tokens, minutes) in [(1000, 1.0), (9000, 2), (3000, 9)] { try step(w, "build", "apple_engineering", "sonnet", fresh: tokens, minutes: minutes) }
        let built = try XCTUnwrap(member("apple_engineering")["record"].arr.first)
        XCTAssertEqual([built["held"].int, built["back"].int, built["failed"].int, built["decided"].int], [2, 1, 1, 4])
        XCTAssertEqual(built["tokens"].int, 3000, "the middle one, fresh tokens only")
        XCTAssertEqual(built["minutes"].dbl, 2, accuracy: 0.1)
        let reviews = try XCTUnwrap(member("qa_debug")["record"].arr.first)
        XCTAssertEqual([reviews["reviews"].int, reviews["found"].int], [5, 3], "a review that finds something has done its work")
    }

    func testModelsAreToldApartOnlyWhenTheRecordCan() throws {
        func r(_ model: String, _ held: Int, _ of: Int) -> JSON { ["provider": "claude", "model": J(model), "held": .int(held), "decided": .int(of), "reviews": 0] }
        XCTAssertEqual(Roster.verdict([r("sonnet", 10, 16), r("opus", 18, 22)]), "Too few runs to say which model does better here.")
        XCTAssertEqual(Roster.verdict([r("sonnet", 8, 40), r("opus", 36, 40)]), "opus held more often: 36 of 40 runs, sonnet 8 of 40.")
        XCTAssertEqual(Roster.verdict([r("sonnet", 8, 40)]), "", "nothing to compare")
    }

    func testToolsShowTheirUseAndTheirFailures() throws {
        let w = try project()
        let agent = try DB.x("INSERT INTO spans(work_id,project,kind,name,started,ended,ok) VALUES(?,?,?,?,?,?,?)", w, "demo", "agent", "build:apple_engineering", now(), now(), 1).lastRowId
        for (name, ok) in [("mcp__studio__file_read", 1), ("mcp_studio_file_read", 1), ("mcp__studio__apple_test", 0), ("mcp__other__file_list", 1), ("StructuredOutput", 1)] {
            try DB.x("INSERT INTO spans(parent,work_id,project,kind,name,started,ended,ok) VALUES(?,?,?,?,?,?,?,?)", agent, w, "demo", "tool", name, now(), now(), ok)
        }
        let m = try member("apple_engineering"), tools = m["tools"].arr
        XCTAssertEqual(m["runs"].int, 1)
        XCTAssertEqual(tools.first?["name"].s, "file_read", "the most used first")
        XCTAssertEqual(tools.first?["used"].int, 2, "Gemini CLI writes the name with single underscores")
        XCTAssertEqual(tools.first { $0["name"].s == "file_list" }?["used"].int, 0, "the tool of another server is not the studio's")
        XCTAssertEqual(tools.first { $0["name"].s == "apple_test" }?["bad"].int, 1)
        XCTAssertFalse(tools.contains { $0["name"].s == "StructuredOutput" }, "not a tool that can be switched")
        XCTAssertTrue(tools.contains { $0["used"].int == 0 && $0["on"].truthy }, "what is offered and never used is there, too")
        try MCPServer.setTool("engineer", "file_read", enabled: false)
        XCTAssertEqual(try member("apple_engineering")["tools"].arr.first { $0["name"].s == "file_read" }?["on"], .bool(false))
    }

    func testALimitSaysWhatItWouldHaveMeant() throws {
        let a = try project(), b = try project("two"), c = try project("three")
        for (w, n) in [(a, 100_000), (b, 400_000), (c, 900_000)] { try step(w, "build", "apple_engineering", "sonnet", fresh: n, minutes: 1) }
        for o in ["rejected", "rejected", "verified"] { try ran(a, "debug", "apple_engineering", "sonnet", o) }
        try ran(b, "debug", "apple_engineering", "sonnet", "verified"); try ran(c, "debug", "apple_engineering", "sonnet", "verified")
        let marks = try Roster.marks()
        XCTAssertEqual(marks["work_token_budget"].arr.map(\.int), [100_000, 400_000, 900_000])
        XCTAssertEqual(marks["debug_rounds"].arr.map(\.int), [1, 1, 3], "which repair of its item it was")
        XCTAssertEqual(Roster.meaning("work_token_budget", 500_000, marks), "1 of 3 items took more than this.")
        XCTAssertEqual(Roster.meaning("work_token_budget", 1_000_000, marks), "None of 3 items took more than this. The largest took 900k.")
        XCTAssertEqual(Roster.meaning("work_token_budget", 0, marks), "No cap. The largest of 3 items took 900k.")
        XCTAssertEqual(Roster.meaning("work_token_budget", 500_000, ["work_token_budget": [619_000]]), "The only item so far took 619k.")
        XCTAssertEqual(Roster.meaning("debug_rounds", 1, marks), "2 of 3 repairs that passed did so in the first round.")
        XCTAssertEqual(Roster.meaning("debug_rounds", 3, marks), "3 of 3 repairs that passed did so in the first 3 rounds.")
        XCTAssertEqual(Roster.meaning("debug_rounds", 0, marks), "No repairs: 3 that passed would not have been tried.")
        XCTAssertEqual(Roster.meaning("lessons.k", 3, marks), "", "nothing recorded says what a lesson was worth")
    }

    /// The limit holds for the repairs of failing checks and for those of a review, each for itself (Workflow.verify, Workflow.qa).
    func testARoundIsCountedAsTheLimitCountsIt() throws {
        let w = try project()
        func rounds(_ steps: [(String, String)]) throws -> [Int] {
            try DB.x("DELETE FROM routing")
            for (node, o) in steps { try ran(w, node, "apple_engineering", "sonnet", o) }
            return try Roster.marks()["debug_rounds"].arr.map(\.int)
        }
        XCTAssertEqual(try rounds([("build", "verified"), ("debug", "rejected"), ("debug", "verified"), ("qa", "verified"), ("debug", "verified"), ("qa", "verified"), ("debug", "verified")]),
                       [1, 2, 2], "two for the checks, then two for the review: a limit of 2 allowed them all")
        XCTAssertEqual(try rounds([("build", "verified"), ("debug", "failed"), ("debug", "failed"), ("debug", "verified")]), [1], "a call that failed is made again in the same round")
        XCTAssertEqual(try rounds([("build", "verified"), ("debug", "rejected"), ("debug", "verified"), ("build", "verified"), ("debug", "verified")]), [1, 2], "a new build begins again")
        XCTAssertEqual(try rounds([("qa", "verified"), ("debug", "rejected"), ("debug", "verified")]), [1], "the repair of a repair is one for the checks")
    }

    func testNowIsWhatRunsAndWhoIsNext() throws {
        let w = try project()
        XCTAssertEqual(try Roster.now(running: true)["next"]["work"].int, w)
        try DB.workSet(w, ["state": "running", "payload": "{\"token_budget\": 50000}"])
        try step(w, "build", "apple_engineering", "sonnet", fresh: 20_000, minutes: 5)
        try step(w, "qa", "qa_debug", "sonnet", fresh: 10, minutes: 2, state: "running")
        let one = try XCTUnwrap(Roster.now(running: true)["running"].arr.first)
        XCTAssertEqual([one["step"].s, one["specialist"].s, one["model"].s], ["qa", "qa_debug", "sonnet"])
        XCTAssertEqual([one["spent"].int, one["cap"].int], [20_000, 50_000])
        XCTAssertTrue(try Roster.now(running: false)["running"].arr.isEmpty, "a step that a stopped studio left behind does not run")
        XCTAssertTrue(try Roster.now(app: "other", running: true)["running"].arr.isEmpty)
    }

    func testNobodyIsNextWhileNothingCanStart() throws {
        try project()
        XCTAssertEqual(try Roster.now(running: true)["waiting"].int, 1)
        try DB.kvSet("paused_all", true)
        XCTAssertTrue(try Roster.now(running: true)["next"].isNull, "everything is paused")
        try DB.kvSet("paused_all", false)
        try "{broken".write(toFile: Files.join(Config.home(), "config.json"), atomically: true, encoding: .utf8)
        XCTAssertNotNil(Config.damage())
        XCTAssertTrue(try Roster.now(running: true)["next"].isNull, "the scheduler starts nothing while the settings do not apply")
    }

    /// The pickers keep the effort when the provider or the model changes, and the new one may not have it.
    func testAnEffortFollowsToAnotherProvider() throws {
        XCTAssertThrowsError(try Models.validated(provider: "codex", model: nil, effort: "max"))
        for (effort, provider, model) in [("max", "codex", ""), ("max", "", Models.known("codex").first ?? ""), ("high", "codex", ""), ("", "codex", ""), ("max", "claude", ""), ("max", "", "")] {
            let kept = Models.fitting(effort, provider: provider, model: model)
            XCTAssertNoThrow(try Models.validated(provider: provider, model: model, effort: kept), "\(effort) for \(provider)\(model)")
        }
        XCTAssertEqual(Models.fitting("max", provider: "codex", model: ""), "xhigh", "the nearest one below")
        XCTAssertEqual(Models.fitting("max", provider: "claude", model: ""), "max")
        XCTAssertEqual(Models.fitting("", provider: "codex", model: ""), "", "none stays none")
    }

    func testTheCommandSaysTheSame() throws {
        try project(); try fresh("claude_sub", 10); try fresh("codex_sub", 95)
        var o = CLI.Out()
        try CLI.models(CLI.Args(["crew", "apple_engineering", "--app", "demo"], ["app": true, "os": true]), &o)
        XCTAssertTrue(o.text.contains("next: claude"), o.text)
        XCTAssertTrue(o.text.contains("codex:"), "and why not the other one: \(o.text)")
    }
}
