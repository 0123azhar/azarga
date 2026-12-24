// Port of the data half of tests/test_ui.py: AppState is what the Mac app renders and acts through (no HTTP page in Swift).
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class AppStateTests: Base {
    var w = 0, started = 0
    private var oldStarter: (() -> Void)!

    override func setUpWithError() throws {
        try super.setUpWithError()
        oldStarter = Decide.starter
        Decide.starter = { [unowned self] in started += 1 }
        w = try project()
    }

    override func tearDownWithError() throws {
        Decide.starter = oldStarter
        try super.tearDownWithError()
    }

    /// Work from five weeks ago showed as "Wed 10:38", and a reset in 30 days as "Fri 02:30": both read as this week.
    func testATimeInAnotherWeekSaysItsDate() throws {
        let noon = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))).timeIntervalSince1970, day = 86400.0
        XCTAssertEqual([-3600, -2 * day, 2 * day, -35 * day, 30 * day, -400 * day].map { AppState.when(noon + $0, at: noon) },
                       ["11:00", "Mon 12:00", "Fri 12:00", "18 Nov 12:00", "22 Jan 12:00", "18 Nov 2025"])
        XCTAssertEqual(AppState.when(0), "")
        XCTAssertEqual(AppState.when(nil), "")
    }

    /// A crash or a restart of the Mac leaves work marked as running. "Start studio" had nothing to start, and its button was disabled.
    func testStartTakesUpWorkThatWasCutOff() throws {
        for state in ["running", "waiting_quota"] {
            try DB.workSet(w, ["state": state, "not_before": now() + 3600])
            let s = try AppState.state()
            XCTAssertTrue(s["can_start"].truthy, state)
            XCTAssertEqual(s["queued"].int, state == "running" ? 1 : 0)
            XCTAssertFalse(s["apps"].dump().contains("working on it now"), "nobody is")
            XCTAssertEqual(try AppState.start(), "The studio has started working.", state)
        }
        XCTAssertEqual(started, 2)
        try DB.workSet(w, ["state": "done"])
        XCTAssertFalse(try AppState.state()["can_start"].truthy)
        XCTAssertTrue(try AppState.start().hasPrefix("Nothing to start"))
    }

    /// Everything paused ends the scheduler. Resuming everything, or one app, left its work queued with nobody to run it.
    func testResumingStartsTheStudioAgain() throws {
        let slug = try XCTUnwrap(DB.work(w))["project"].s
        XCTAssertEqual(try AppState.pauseAll(true)["message"].s, "Everything is paused.")
        XCTAssertFalse(try AppState.state()["can_start"].truthy)
        XCTAssertEqual(started, 0)
        XCTAssertEqual(try AppState.pauseAll(false)["message"].s, "Resumed. The studio has started working.")
        XCTAssertEqual(started, 1)
        XCTAssertTrue(try AppState.setApp(slug, active: false)["message"].s.hasPrefix("Deactivated"))
        XCTAssertEqual(started, 1)
        XCTAssertTrue(OwnerMCP().call("set_app_state", ["app": J(slug), "state": "active"]).contains("The studio has started working."))
        XCTAssertEqual(started, 2)
        XCTAssertThrowsError(try AppState.setApp("nope", active: true)) { XCTAssertEqual("\($0)", "unknown app nope") }
    }

    /// "The studio has started working." was said while everything was paused, and for an app that is deactivated. Nobody worked on it.
    func testQueuedWorkSaysWhatItWaitsFor() throws {
        func queue() -> String { AppState.enqueue("demo", "fix", "Louder alarm")["message"].s.components(separatedBy: ". ").dropFirst().joined(separator: ". ") }
        func state() throws -> String { try AppState.apps()[0]["now"].s }
        try project("other")
        _ = try AppState.pauseAll(true)
        XCTAssertEqual(queue(), "Everything is paused: work starts after Resume everything.")
        XCTAssertTrue(try state().contains("is queued until you press Resume everything"))
        XCTAssertEqual(started, 0)
        _ = try AppState.pauseAll(false)
        _ = try AppState.setApp("demo", active: false)
        XCTAssertEqual(queue(), "Demo is deactivated: its work starts after you reactivate it.")
        XCTAssertTrue(try state().contains("is queued until you reactivate the app"))
        started = 0
        _ = try AppState.setApp("demo", active: true)
        XCTAssertEqual(queue(), "The studio has started working.")
        XCTAssertEqual(started, 2)
        // the window offers "Remove" for the owner's own work that never started, which it reads from the row
        let row = try XCTUnwrap(try AppState.apps()[0]["work"].arr.first)
        XCTAssertEqual([row["title"], row["by"], row["attempts"]], ["Louder alarm", "owner", 0])
    }

    /// A paused step said "now" and pulsed. A cancelled item said "stuck … Needs your decision", and there was nothing to decide.
    func testAStepSaysNowOnlyWhileItRuns() throws {
        for (state, step, word) in [("running", "cur", "now"), ("queued", "cur", "next"), ("waiting_quota", "cur", "waiting"), ("paused", "cur", "paused"),
                                    ("blocked", "cur stuck", "stuck"), ("failed", "cur stuck", "stuck"), ("waiting_approval", "cur stuck", "needs you"),
                                    ("cancelled", "cancelled", "cancelled")] {
            try DB.workSet(w, ["state": J(state), "stage": "build"])
            let item = try XCTUnwrap(DB.work(w)), build = try XCTUnwrap(AppState.pipeline(item).first { $0["label"].s == "Build" })
            XCTAssertEqual([build["state"].s, build["word"].s], [step, word], state)
            XCTAssertEqual(AppState.fixLoop(item)["word"].s, "not run", state)
            try DB.workSet(w, ["stage": "debug"])
            let fix = AppState.fixLoop(try XCTUnwrap(DB.work(w)))
            XCTAssertEqual([fix["state"].s, fix["word"].s], [step, word], "fixing, \(state)")
        }
    }

    func testQuotaWaitStartsStudioAndDiagnoses() throws {
        try DB.workSet(w, ["state": "waiting_quota", "blocker": "codex 81% used, inside the 20% reserve", "not_before": now() + 3600])
        var d = try AppState.diagnose(w)
        XCTAssertTrue(d["verdict"].strings.joined().contains("Waiting for quota until"))
        XCTAssertTrue(d["verdict"].strings.joined().contains("STALL: the studio is not running"))
        XCTAssertEqual(try Quota.releaseWaits(), 1)
        d = try AppState.diagnose(w)
        XCTAssertTrue(d["verdict"].strings.joined().contains("STALL: runnable now"), d.dump())
        XCTAssertTrue(d["trail"].strings.joined().contains("quota.released"))
        XCTAssertFalse(try AppState.start().contains("Nothing to start"))          // released waits count as work to start
        XCTAssertEqual(started, 1)
    }

    // Only claude and codex were asked, so a wait stayed although the provider that the owner had added was free.
    func testAProviderTheOwnerAddedLiftsAQuotaWait() throws {
        for p in ["claude", "codex"] { try Quota.markThrottled(p, now() + 3600, "test") }
        try DB.workSet(w, ["state": "waiting_quota", "blocker": "throttled", "not_before": now() + 3600])
        XCTAssertEqual(try Quota.releaseIfFree(), 0)
        try Config.set("providers.gemini", ["bin": "", "pool": "gemini", "billing": "subscription", "adapter": "gemini"])
        XCTAssertTrue(try AppState.diagnose(w)["verdict"].strings.joined().contains("But gemini can start now"))
        XCTAssertEqual(try Quota.releaseIfFree(), 1)
        // It has no reading, so it always seems to have room. Work that it may not take waits again: starting it at every usage
        // refresh would only repeat that, with a restore point each time when the app is the studio itself.
        try DB.workSet(w, ["not_before": now() + 3600])
        XCTAssertEqual(try Quota.releaseIfFree(), 0)
        XCTAssertFalse(try AppState.diagnose(w)["verdict"].strings.joined().contains("can start now"))
        try Quota.markThrottled("gemini", now() + 3600, "test")
        XCTAssertEqual(try Quota.releaseIfFree(), 0)
        try DB.kvChange("throttle") { $0 = .object($0.obj.filter { $0.key == "codex" }) }                 // Claude and Gemini have room again
        XCTAssertEqual(try Quota.releaseIfFree(), 1)
        try DB.workSet(w, ["not_before": now() + 3600])
        XCTAssertEqual(try Quota.releaseIfFree(), 1)                                 // Claude: its limit may have come and gone since the last refresh
        // The owner lets another provider take the work. It had room all along, so no refresh would notice.
        for change in [{ [w] in try Models.setWork(w, provider: "gemini", model: nil, effort: nil) },
                       { try Models.setSpecialist("apple_engineering", provider: "gemini", model: nil, effort: nil) },
                       { XCTAssertEqual(CLI.main(["policy", "demo", "--set", #"{"providers": ["claude", "gemini"]}"#]).code, 0) }] as [() throws -> Void] {
            try DB.workSet(w, ["not_before": now() + 3600])
            try change()
            XCTAssertEqual(try DB.work(w)!["not_before"].dbl, 0)
        }
    }

    func testStateAndApproveFromTheApp() throws {
        let (aid, code) = try Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7")
        try DB.workSet(w, ["state": "waiting_approval", "blocker": "approval \(aid)"])
        let st = try AppState.state()
        XCTAssertFalse(st.dump().contains(try XCTUnwrap(code).prefix(4)))
        XCTAssertFalse(st["running"].truthy)
        XCTAssertEqual(st["decisions"][0]["work"].int, w)
        XCTAssertTrue(st["decisions"][0]["text"].s.contains("may I upload build 7?"))
        XCTAssertFalse(try AppState.act(w, Decide.retry)["ok"].truthy)             // not offered for approvals
        let r = try AppState.act(w, Decide.approve)
        XCTAssertTrue(r["ok"].truthy)
        XCTAssertTrue(r["message"].s.contains("started working"))
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s, "approved")
        XCTAssertEqual(started, 1)
        XCTAssertEqual(try AppState.state()["decisions"].arr, [])
    }

    /// An answer waits some seconds for an Undo. Meanwhile the phone can answer, and the studio asks for something else about the same work.
    func testAnAnswerCountsOnlyForTheQuestionThatWasShown() throws {
        func ask(_ build: String) throws -> String {
            let (id, _) = try Approvals.request("demo", "upload", scope("build", J(build)), workId: w, summary: "Upload")
            try DB.workSet(w, ["state": "waiting_approval", "blocker": "approval \(id)"])
            return id
        }
        _ = try ask("7")
        let shown = try XCTUnwrap(Question.about(work: w, in: AppState.state()))
        let next = try ask("8"), now = try XCTUnwrap(Question.about(work: w, in: AppState.state()))
        XCTAssertEqual(shown.text, now.text, "the owner cannot tell them apart by their words")
        XCTAssertFalse(try AppState.act(w, Decide.approve, asked: shown.key)["ok"].truthy)
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", next)?["state"].s, "pending")
        XCTAssertTrue(try AppState.act(w, Decide.approve, asked: now.key)["ok"].truthy)
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", next)?["state"].s, "approved")
    }

    func testAppSectionsShowProgressPerPlatform() throws {
        try DB.x("UPDATE projects SET platforms=? WHERE slug='demo'", "[\"ios\", \"ipados\", \"macos-appstore\"]")
        try DB.workSet(w, ["state": "blocked", "stage": "debug", "blocker": "iPad is locked"])
        let ev = [("mac", "build", "macOS", "this Mac", "pass"), ("mac", "test", "macOS", "this Mac", "fail"), ("mac", "test", "macOS", "this Mac", "pass"),
                  ("build-only", "build", "iOS (compile only, unsigned)", "", "pass"), ("real-device", "build", "iPhone (iPhone 13 Pro)", "iPhone", "pass"),
                  ("real-device", "install+launch", "iPhone (iPhone 13 Pro)", "iPhone", "pass"),
                  ("real-device", "install+launch", "iPad (iPad (10th generation))", "My iPad", "fail")]
        for (kind, check, target, device, result) in ev {
            try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,device,result,summary) VALUES(?,?,?,?,?,?,?,?,?)",
                     now(), "demo", w, kind, check, target, device, result, result == "fail" ? "device was locked" : "ok")
        }
        try project("other")
        let apps = Dictionary(uniqueKeysWithValues: try AppState.apps().map { ($0["slug"].s, $0) })
        XCTAssertEqual(Set(apps.keys), ["demo", "other"])
        let a = try XCTUnwrap(apps["demo"])
        XCTAssertTrue(a["now"].s.contains("blocked, needs you (iPad is locked)"), a["now"].s)
        XCTAssertEqual(a["platforms"].arr.map { $0["name"].s }, ["iOS (iPhone)", "iPadOS (iPad)", "macOS"])
        let pl = Dictionary(uniqueKeysWithValues: a["platforms"].arr.map { ($0["name"].s, $0) })
        XCTAssertEqual(pl["iOS (iPhone)"]!["state"].s, "pass"); XCTAssertEqual(pl["iOS (iPhone)"]!["summary"].s, "All 4 checks pass")
        XCTAssertEqual(pl["macOS"]!["state"].s, "partial")                         // latest test run passed; launch not done yet
        XCTAssertEqual(pl["macOS"]!["steps"].arr.map { $0["result"].s }, ["pass", "pass", "none"])
        // The check asked for evidence that nothing recorded: no Mac app could pass it, however often it was launched and checked again.
        try Apple.record("demo", w, "ui", "launch", "this Mac", "pass", "launched for UI testing on this Mac")
        func mac() throws -> String { try AppState.platforms(XCTUnwrap(DB.project("demo"))).last?["summary"].s ?? "" }
        XCTAssertEqual(try mac(), "All 3 checks pass")
        try Apple.record("demo", w, "real-device", "runtime", "macOS (this Mac)", "fail", "exited within 20s on this Mac")   // the proof gate's run
        XCTAssertEqual(try mac(), "1 of 3 checks failing")
        let ipad = pl["iPadOS (iPad)"]!
        XCTAssertEqual(ipad["state"].s, "fail")
        XCTAssertEqual(ipad["steps"].arr.map { $0["result"].s }, ["pass", "pass", "none", "fail"])
        XCTAssertEqual(ipad["steps"][3]["note"].s, "device was locked")
        XCTAssertEqual(a["platforms"].arr.map { $0["work"].s }, Array(repeating: "1 open work item · #\(w) blocked, needs you", count: 3))
        _ = AppState.enqueue("demo", "fix", "iPad only", os: "ipados")
        let again = try XCTUnwrap(try AppState.apps().first { $0["slug"].s == "demo" })
        XCTAssertEqual(again["platforms"].arr.map { $0["open"].int }, [1, 2, 1])   // OS work counts only on its OS
        XCTAssertEqual(again["work"].arr.first { $0["title"].s == "iPad only" }?["os"].s, "ipados")
        let pipe = Dictionary(uniqueKeysWithValues: a["pipeline"].arr.map { ($0["label"].s, $0["state"].s) })
        XCTAssertEqual([pipe["Research"], pipe["Build"], pipe["Build and test"], pipe["Independent QA"]], ["skip", "done", "cur stuck", "todo"])
        XCTAssertEqual(apps["other"]!["platforms"].arr.map { $0["summary"].s }, ["Not started"])
        XCTAssertEqual(["iOS (iPhone)", "iPadOS (iPad)", "macOS"].map { pl[$0]!["pct"].int }, [100, 50, 67])
    }

    func testNowNamesTheRunningItemAndEachItemHasItsOwnSteps() throws {
        try DB.workSet(w, ["state": "running", "stage": "qa"])
        let later = try DB.x("INSERT INTO work(project,kind,title,state,created,updated) VALUES('demo','fix','Later fix','queued',?,?)", now(), now()).lastRowId
        let build = Spans.open("step", "build", work: w, project: "demo", parent: 0)
        let agent = Spans.open("agent", "build:x", work: w, project: "demo", parent: build)
        Spans.tools([["name": "t", "start": .double(now()), "error": "boom"], ["name": "t", "start": .double(now())]], parent: agent, work: w, project: "demo", provider: "sim")
        Spans.close(agent, ok: true); Spans.close(build, ok: true)
        for n in ["verify", "debug", "verify"] { Spans.close(Spans.open("step", n, work: w, project: "demo", parent: 0), ok: true) }
        let a = try XCTUnwrap(try AppState.apps().first { $0["slug"].s == "demo" })
        XCTAssertTrue(a["now"].s.hasPrefix("Now: #\(w) "), a["now"].s)                // not the newer queued item
        let items = Dictionary(uniqueKeysWithValues: a["work"].arr.map { ($0["id"].int, $0) })
        XCTAssertEqual([items[w]!["current"].truthy, items[later]!["current"].truthy], [true, false])
        let steps = Dictionary(uniqueKeysWithValues: items[w]!["pipeline"].arr.map { ($0["label"].s, $0) })
        XCTAssertEqual(steps["Build"]!["note"].s, "Ran once, 0s in total; 2 tool calls, 1 failed.")
        XCTAssertTrue(steps["Build and test"]!["ran"].s.hasPrefix("ran 3×"), steps["Build and test"]!["ran"].s)   // debug rounds count here
        XCTAssertEqual(Set(items[later]!["pipeline"].arr.map { $0["state"].s }), ["skip", "todo"])      // queued: its own lane, nothing run
        XCTAssertEqual(items[later]!["loop"]["state"].s, "none")                                         // the fix loop only lights up once it runs
        try DB.workSet(w, ["state": "done"])
        XCTAssertTrue(try AppState.apps()[0]["now"].s.hasPrefix("Now: #\(later) "))
    }

    /// Reading the state trained a model of the words that criteria use, anew in each command, to say whether a fix is a short one: two thirds
    /// of the time. And the chart of a short fix said that it had planned.
    func testTheChartOfAFixAsksNoModel() throws {
        Learn.needsCache = nil
        let fix = try Projects.enqueue("demo", "fix", "The title of the list is cut off", payload: ["pipeline": "small", "acceptance": ["The list shows the whole title"]])
        func chart() throws -> [String] {
            let item = try XCTUnwrap(try AppState.state()["apps"][0]["work"].arr.first { $0["id"].int == fix })
            return item["pipeline"].arr.prefix(5).map { $0["state"].s }
        }
        XCTAssertEqual(try chart(), ["skip", "skip", "skip", "todo", "todo"])
        try DB.workSet(fix, ["state": "running", "stage": "verify"])
        XCTAssertEqual(try chart(), ["skip", "skip", "skip", "done", "cur"])
        XCTAssertNil(Learn.needsCache)
        try DB.workSet(fix, ["payload": "{\"start\": \"qa\"}", "state": "queued", "stage": ""])
        XCTAssertEqual(try chart(), ["skip", "skip", "skip", "skip", "skip"], "the owner chose where it starts")
    }

    func testChooseWhichOsToBuildFor() throws {
        XCTAssertEqual(try AppState.apps()[0]["choices"].arr.map { "\($0["family"].s):\($0["on"].truthy)" }, ["ios:true", "ipados:false", "macos:false"])
        XCTAssertFalse(AppState.setPlatform("demo", "ios", false)["ok"].truthy)    // the last OS cannot be removed
        XCTAssertTrue(AppState.setPlatform("demo", "macos", true)["ok"].truthy)
        XCTAssertTrue(AppState.setPlatform("demo", "ios", false)["ok"].truthy)
        let p = try XCTUnwrap(DB.project("demo"))
        XCTAssertEqual(p["platforms"].strings, ["macos-appstore"])
        XCTAssertEqual(Workflow.checkTargets(p).map { "\($0.0):\($0.1)" }, ["macos:test"])   // no iOS compile once iOS and iPadOS are off
        XCTAssertEqual(try AppState.apps()[0]["platforms"].arr.map { $0["name"].s }, ["macOS"])
        XCTAssertFalse(AppState.setPlatform("demo", "watchos", true)["ok"].truthy)
        XCTAssertEqual(try Projects.setPlatform("demo", "ios", true), ["ios", "macos-appstore"])
        XCTAssertFalse(try AppState.act(w, Decide.approve)["ok"].truthy)           // nothing waiting
    }

    func testOwnerCanAssignOnlyBuiltInToolsToAgentRoles() throws {
        XCTAssertTrue(MCPServer.allowedTools(for: "engineer").contains("apple_build"))
        try MCPServer.setTool("engineer", "apple_build", enabled: false)
        XCTAssertFalse(MCPServer.allowedTools(for: "engineer").contains("apple_build"))
        XCTAssertTrue(Models.state()["tools"]["roles"].arr.first { $0["role"].s == "engineer" }!["tools"].strings.contains("project_check"))
        try MCPServer.setTool("engineer", "apple_build", enabled: true)
        XCTAssertTrue(MCPServer.allowedTools(for: "engineer").contains("apple_build"))
        XCTAssertThrowsError(try MCPServer.setTool("research", "apple_build", enabled: true))
    }

    // The window takes a drop only for a tool in "available", and offers what is in "catalog". A tool taken off left both for good.
    func testAToolTakenOffCanBeGivenBack() throws {
        func engineer() -> JSON { Models.state()["tools"]["roles"].arr.first { $0["role"].s == "engineer" }! }
        try MCPServer.setTool("engineer", "apple_build", enabled: false)
        XCTAssertFalse(engineer()["tools"].strings.contains("apple_build"))
        XCTAssertTrue(engineer()["available"].strings.contains("apple_build"))
        XCTAssertTrue(Models.state()["tools"]["catalog"].strings.contains("apple_build"))
        _ = try Components.flip("web", on: false, confirmed: true)                        // switched off for everyone: not on offer
        XCTAssertTrue(MCPServer.web.isDisjoint(with: engineer()["available"].strings))
    }

    // Both names give the id custom_qa_bot, and the second agent replaced the first without a word.
    func testANewAgentOrRoleNeverReplacesAnother() throws {
        let first = try MCPServer.saveCustomAgent(name: "QA Bot", description: "Checks builds.", baseRole: "qa", tools: ["project_check"])
        XCTAssertThrowsError(try MCPServer.saveCustomAgent(name: "QA-Bot", description: "Reads.", baseRole: "research", tools: ["repo_status"])) {
            XCTAssertTrue("\($0)".hasPrefix("the agent QA Bot exists already"), "\($0)")
        }
        XCTAssertEqual(MCPServer.customAgents().map { $0["description"].s }, ["Checks builds."])
        _ = try MCPServer.saveCustomAgent(id: first, name: "QA Bot", description: "Checks more.", baseRole: "qa", tools: ["project_check"])
        XCTAssertEqual(MCPServer.customAgents().map { $0["description"].s }, ["Checks more."])
        _ = try MCPServer.saveCustomRole(name: "Build review", description: "Checks.", baseRole: "engineer", tools: ["repo_status"])
        XCTAssertThrowsError(try MCPServer.saveCustomRole(name: "build-review", description: "Other.", baseRole: "engineer", tools: ["project_check"]))
    }

    func testOwnerCanBuildCustomAgentFromDescribedRoleAndTools() throws {
        let id = try MCPServer.saveCustomAgent(name: "Build Sheriff", description: "Checks every build before release.",
                                               baseRole: "engineer", tools: ["repo_status", "project_check"])
        XCTAssertTrue(id.hasPrefix("custom_"))
        let state = Models.state()
        XCTAssertEqual(state["tools"]["role_descriptions"]["engineer"].s, "Builds, changes and verifies product code.")
        XCTAssertFalse(state["tools"]["descriptions"]["project_check"].s.isEmpty)
        XCTAssertEqual(Set(MCPServer.allowedTools(for: id)), ["repo_status", "project_check"])
        XCTAssertNotNil(Experts.specialist(id))
        XCTAssertTrue(state["specialists"].arr.contains { $0["name"].s == id })
        XCTAssertThrowsError(try MCPServer.saveCustomAgent(name: "Unsafe", description: "No", baseRole: "research", tools: ["apple_build"]))
        try MCPServer.deleteCustomAgent(id)
        XCTAssertNil(Experts.specialist(id))
    }

    func testOwnerCanCreateRoleThenAssignItToNamedAgent() throws {
        let role = try MCPServer.saveCustomRole(name: "Build review", description: "Checks builds before release.",
                                                baseRole: "engineer", tools: ["repo_status", "project_check"])
        let agent = try MCPServer.saveCustomAgent(name: "Riley", description: "Owns build review.",
                                                  baseRole: role, tools: ["project_check"])
        XCTAssertEqual(Set(MCPServer.allowedTools(for: role)), ["repo_status", "project_check"])
        XCTAssertEqual(Set(MCPServer.allowedTools(for: agent)), ["project_check"])
        XCTAssertNotNil(Experts.specialist(agent))
        XCTAssertThrowsError(try MCPServer.deleteCustomRole(role))
        try MCPServer.deleteCustomAgent(agent)
        try MCPServer.deleteCustomRole(role)
    }
}
