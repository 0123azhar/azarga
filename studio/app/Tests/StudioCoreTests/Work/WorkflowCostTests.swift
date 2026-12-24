// Token cost of work runs (see the #10 investigation): light route, session carried build → debug, QA from the diff, pause keeps the session.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class WorkflowCostTests: WorkflowBase {
    func testFeatureSkipsPlanUnlessAsked() {
        XCTAssertEqual(Workflow.entry(["kind": "feature", "payload": "{}"]), "build")
        XCTAssertEqual(Workflow.entry(["kind": "feature", "payload": #"{"plan":true}"#]), "plan")
        XCTAssertEqual(Workflow.entry(["kind": "product", "payload": "{}"]), "research")
    }

    func testAcceptanceFromPayloadTextOrList() {
        XCTAssertEqual(Workflow.acceptance([:], ["payload": ["acceptance": "swift test passes"]]), ["swift test passes"])
        XCTAssertEqual(Workflow.acceptance([:], ["payload": ["acceptance": ["a", "b"]]]), ["a", "b"])
        XCTAssertEqual(Workflow.acceptance(["plan": ["acceptance": ["p"]]], ["payload": ["acceptance": "x"]]), ["p", "x"])
    }

    func testFirstVersionKeepsTheTitleAndDistinctInstructionsThroughQA() throws {
        let w = try Projects.enqueue(slug, "feature", "Build a timer with a custom label",
                                     payload: ["instructions": "Save the label", "idea": "Save the label"])
        let work = try XCTUnwrap(DB.work(w))
        XCTAssertEqual(Verification.brief(work), "Build a timer with a custom label\nSave the label")
        let out = try Workflow.run(w)
        XCTAssertEqual(Set(try steps(w).keys), ["build:0", "qa:0"])
        XCTAssertEqual(out["qa"]["acceptance_checks"][0]["criterion"].s, "Build a timer with a custom label Save the label")
        try DB.workSet(w, ["state": "done"])
        XCTAssertFalse(try AppState.suggestions(slug, "ios").contains { $0["title"].s.hasPrefix("QA pass") })
    }

    func testRepeatedFixesGetHistoryGuardrailAndHighRisk() throws {
        for title in ["Alarm does not ring on time", "Fix system alarm scheduling", "Alarm still fails on device"] {
            let id = try Projects.enqueue(slug, "fix", title, payload: ["instructions": "AlarmKit alarm does not go off"])
            try DB.workSet(id, ["state": "done"])
        }
        let w = try Projects.enqueue(slug, "fix", "Alarm did not go off", payload: ["instructions": "Fix AlarmKit scheduling on device"])
        XCTAssertGreaterThanOrEqual(Verification.similar(w).count, 2)
        XCTAssertEqual(Verification.risk(w, kind: "fix"), "high")
        let criteria = Workflow.acceptance([:], try XCTUnwrap(DB.work(w)))
        XCTAssertTrue(criteria.contains { $0.contains("earlier attempt") })
        XCTAssertTrue(Verification.historyPrompt(w).contains("RELATED EARLIER WORK"))
    }

    func testDebugContinuesBuildSessionAndQaGetsBase() throws {
        try DB.kvSet("sim_checks", ["fail", "pass"])
        let w = try Projects.enqueue(slug, "feature", "Add timer\nwith details below", payload: ["details": "the real request", "provider": "claude"])
        let out = try Workflow.run(w)
        XCTAssertNil(try steps(w)["plan:0"])                                              // light route
        let rows = try DB.q("SELECT key, session_id, role FROM steps WHERE work_id=? AND state='done' ORDER BY id", w)
        let build = try XCTUnwrap(rows.first { $0["key"].s == "build:0" }), debug = try XCTUnwrap(rows.first { $0["key"].s == "debug:1" })
        XCTAssertEqual(debug["session_id"].s, build["session_id"].s)                         // same session, no re-exploration
        XCTAssertEqual(debug["role"].s, build["role"].s)
        XCTAssertFalse(out["base"].s.isEmpty)                                                 // QA diffs base..HEAD
        let ev = try DB.q("SELECT data FROM audit WHERE work_id=? AND event='agent.start'", w).map { $0["data"].s }
        XCTAssertTrue(ev.contains { $0.contains(#""continued":true"#) }, ev.joined(separator: "\n"))
    }

    func testPauseMarksRunningStepPausedAndResumeContinuesIt() throws {
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        try DB.x("INSERT INTO steps(work_id,project,node,role,provider,model,effort,state,started,key,session_id) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                 w, slug, "build", "apple_engineering", "claude", "sim", "", "running", now(), "build:0", "sim-keep")
        _ = try Projects.setWorkState(w, "pause")
        XCTAssertEqual(try DB.q("SELECT state FROM steps WHERE work_id=?", w).first?["state"].s, "paused")
        _ = try Projects.setWorkState(w, "resume")
        _ = try Workflow.run(w)
        XCTAssertEqual(try DB.q("SELECT session_id FROM steps WHERE work_id=? AND key='build:0' AND state='done'", w).first?["session_id"].s, "sim-keep")
    }

    func testRetryNowRequeuesQuotaWait() throws {
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        try DB.workSet(w, ["state": "waiting_quota", "not_before": now() + 9999, "blocker": "old reason"])
        XCTAssertEqual(try Projects.setWorkState(w, "resume"), "queued")
        let row = try XCTUnwrap(DB.work(w))
        XCTAssertEqual(row["not_before"].dbl, 0); XCTAssertEqual(row["blocker"].s, "")
    }

    // MARK: QA routing (pilot app #22: top-tier QA 17x at 30k–190k fresh tokens each)

    /// Work 23: six full QAs on opus/high. Every QA after the first is a diff-only re-check at the mid tier, whatever the diff or cause.
    func testQaRoutingFullFirstThenMidTierRecheck() throws {
        let first = Workflow.qaRoute(prior: [:], diff: (0, 0))
        XCTAssertFalse(first.recheck); XCTAssertNil(first.tier, "the first QA keeps the routed (top for high risk) tier")
        let prior: JSON = ["commit": "abc123", "passed": false]
        for d in [(40, 2), (900, 3), (10, 9)] {
            let re = Workflow.qaRoute(prior: prior, diff: d)
            XCTAssertTrue(re.recheck, re.why); XCTAssertEqual(re.tier, "standard")
        }
        XCTAssertFalse(Workflow.qaRoute(prior: prior, diff: (0, 0)).recheck, "nothing to diff: full review")
        XCTAssertFalse(Workflow.qaRoute(prior: ["commit": "abc123"], diff: (5, 1)).recheck, "no earlier verdict to reuse")
        try Config.set("qa.recheck_tier", "cheap")
        XCTAssertEqual(Workflow.qaRoute(prior: prior, diff: (40, 2)).tier, "cheap", "the re-check tier is configurable")
    }

    func testRecheckPromptReviewsOnlyTheDiffAndCarriesTheReport() {
        let prior: JSON = ["commit": "abc1234567890", "findings": [["severity": "P1", "title": "Legacy request still pending", "file": "App/Alarm.swift"]],
                           "acceptance_checks": [["criterion": "Alarm rings", "passed": false, "method": "real-device", "evidence": "needs device"]]]
        let p = Workflow.recheckPrompt(prior, since: "def4567890", acc: ["Alarm rings"])
        for s in ["git diff def4567890..HEAD", "P1 Legacy request still pending (App/Alarm.swift)", "carried from QA at abc1234567", "Alarm rings: not passed", "do not rerun the full suite"] {
            XCTAssertTrue(p.contains(s), s)
        }
    }

    /// The prompt cuts a long criterion, and QA copies the line. Only the number still says which criterion it is.
    func testACheckCopiedFromTheRecheckPromptFindsItsCriterion() throws {
        let long = "A unit test shows that " + String(repeating: "every alarm keeps its own note and ", count: 6) + "nothing else changes.", acc = ["Alarm rings", long]
        let prior: JSON = ["acceptance_checks": [["criterion": J(long), "passed": true, "method": "automated", "evidence": "seen"]]]
        let line = try XCTUnwrap(Workflow.recheckPrompt(prior, since: "def4567890", acc: acc).components(separatedBy: "\n").first { $0.contains("every alarm") })
        let copied: JSON = ["acceptance_checks": [["criterion": J(String(line.dropFirst(2)).components(separatedBy: ": passed")[0]), "passed": true]]]
        XCTAssertEqual(Proof.named(copied, acc).arr.map { $0["criterion"].s }, [long], line)
    }

    func testDiffSizeCountsLinesAndFiles() throws {
        let cwd = p["workdir"].s, a = Git.head(cwd)
        try Files.write(Files.join(cwd, "x.txt"), "1\n2\n3\n")
        try Git.check(cwd, "add", "-A"); try Git.check(cwd, "commit", "-qm", "x")
        let d = Workflow.diffSize(cwd, a, Git.head(cwd))
        XCTAssertEqual(d.files, 1); XCTAssertEqual(d.lines, 3)
    }

    // MARK: per-step budget and cost breakdown

    func testQaBudgetStopsTheLoopBeforeTheItemCap() throws {
        let w = try Projects.enqueue(slug, "fix", "Fix crash"), row = try XCTUnwrap(DB.work(w))
        try Config.set("work_token_budget", 0)
        try Config.set("node_token_budget.qa", 1000)
        XCTAssertNoThrow(try Experts.checkBudget(row, w, "qa", 0, continuing: false), "the first QA always runs")
        try DB.x("INSERT INTO steps(work_id,project,node,key,state,tokens) VALUES(?,?,?,?,?,?)", w, slug, "qa", "qa:0", "done", #"{"input":700,"output":100}"#)
        XCTAssertThrowsError(try Experts.checkBudget(row, w, "qa", 1, continuing: false)) { e in   // 800 + ~800 forecast > 1000
            XCTAssertTrue("\(e)".contains("qa token budget: stopped before qa round 1") && "\(e)".contains("800 of its 1,000"), "\(e)")
        }
        XCTAssertNoThrow(try Experts.checkBudget(row, w, "debug", 1, continuing: false), "other steps are not capped by the QA budget")
        var payload = row["payload"].obj; payload["node_budget"] = ["qa": 0]   // 0 for this item: no QA cap
        try DB.workSet(w, ["payload": JSON.object(payload).dump()])
        XCTAssertNoThrow(try Experts.checkBudget(try XCTUnwrap(DB.work(w)), w, "qa", 1, continuing: false))
        XCTAssertTrue(OwnerMCP().call("set_token_limit", ["key": "node_token_budget.qa", "value": 300000]).hasPrefix("OK"))
        XCTAssertEqual(Config.get("node_token_budget")["qa"].int, 300000)
    }

    /// Pilot app #27: its first review cost 204k of 400k tokens, and the item stopped before a re-check, which costs about 45k in that app.
    func testARecheckIsForecastAtItsUsualPrice() throws {
        try Config.set("work_token_budget", 0)
        try Config.set("node_token_budget.qa", 1000)
        func spent(_ w: Int, _ key: String, _ n: Int) throws {
            try DB.x("INSERT INTO steps(work_id,project,node,key,state,tokens) VALUES(?,?,'qa',?,'done',?)", w, slug, key, (["input": .int(n), "output": 0] as JSON).dump())
        }
        let old = try Projects.enqueue(slug, "fix", "Old"), w = try Projects.enqueue(slug, "fix", "New"), row = try XCTUnwrap(DB.work(w))
        try spent(w, "qa:0", 600)
        for (key, n) in [("qa:2", 900), ("qa:3", 150), ("qa:4", 100)] { try spent(old, key, n) }
        XCTAssertNil(try Experts.usualReview(slug, recheck: true), "two say nothing yet: the first review came in round 2")
        XCTAssertThrowsError(try Experts.checkBudget(row, w, "qa", 1, continuing: false, recheck: true))
        try spent(old, "qa:5", 700)
        XCTAssertEqual(try Experts.usualReview(slug, recheck: true), 150, "one expensive one does not count for more")
        XCTAssertNoThrow(try Experts.checkBudget(row, w, "qa", 1, continuing: false, recheck: true))
        XCTAssertThrowsError(try Experts.checkBudget(row, w, "qa", 1, continuing: false), "a full review after the item was reopened")
        try spent(w, "qa:1", 300)
        XCTAssertThrowsError(try Experts.checkBudget(row, w, "qa", 2, continuing: false, recheck: true), "900 of 1,000 are spent")
        for key in ["qa:1+", "qa:0+.12"] { try spent(w, key, 5) }                                  // a review that went on is no cheap review
        for n in 6...9 { try spent(old, "qa:\(n)+", 5) }
        XCTAssertEqual(try Experts.usualReview(slug, recheck: true), 300)
        XCTAssertThrowsError(try Experts.checkBudget(row, w, "qa", 2, continuing: false, recheck: true), "910 of 1,000, and a review costs 300")
    }

    /// The same item, a day later: its criteria read differently, so it had to be reviewed in full again, and stopped at once.
    func testASecondFullReviewIsForecastAtItsUsualPrice() throws {
        try Config.set("work_token_budget", 0)
        try Config.set("node_token_budget.qa", 1000)
        func reviewed(_ n: Int) throws -> Int {
            let w = try Projects.enqueue(slug, "fix", "Fix \(randomHex(4))")
            try DB.x("INSERT INTO steps(work_id,project,node,key,state,tokens) VALUES(?,?,'qa','qa:0','done',?)", w, slug, (["input": .int(n), "output": 0] as JSON).dump())
            return w
        }
        let w = try reviewed(600), row = try XCTUnwrap(DB.work(w))
        _ = try reviewed(200)
        XCTAssertThrowsError(try Experts.checkBudget(row, w, "qa", 2, continuing: false), "two say nothing yet")
        _ = try reviewed(300)
        XCTAssertEqual(try Experts.usualReview(slug, recheck: false), 300)
        XCTAssertNil(try Experts.usualReview(slug, recheck: true))
        XCTAssertNoThrow(try Experts.checkBudget(row, w, "qa", 2, continuing: false))
    }

    func testWorkCostByNodeModelAndRound() throws {
        let w = try Projects.enqueue(slug, "fix", "Fix crash")
        for (node, key, prov, model, tok, cost) in [("build", "build:0", "claude", "opus", #"{"input":1000,"output":200,"cached":5000}"#, 0.5 as Double?),
                                                    ("qa", "qa:0", "codex", "gpt", #"{"input":3000,"output":100,"cached":0}"#, nil),
                                                    ("qa", "qa:1", "codex", "gpt", #"{"input":3000,"output":100,"cached":0}"#, nil)] {
            try DB.x("INSERT INTO steps(work_id,project,node,key,provider,model,state,tokens,cost_usd) VALUES(?,?,?,?,?,?,?,?,?)", w, slug, node, key, prov, model, "done", tok, cost)
        }
        let c = Spans.workCost(w)
        XCTAssertEqual(c["total"]["fresh"].int, 7400); XCTAssertEqual(c["total"]["cached"].int, 5000); XCTAssertEqual(c["total"]["usd"].dbl, 0.5)
        XCTAssertEqual(c["by_node"].arr.first?["node"].s, "qa"); XCTAssertEqual(c["by_node"].arr.first?["runs"].int, 2)
        XCTAssertEqual(c["by_model"].arr.first?["model"].s, "codex/gpt")
        XCTAssertEqual(c["by_round"].arr.map { $0["round"].s }, ["build:0", "qa:0", "qa:1"])
        XCTAssertTrue(Spans.costLine(w).hasPrefix("7k fresh tokens: qa 6k ×2, build 1k"), Spans.costLine(w))
        let d = try Diag.run("cost", ["work": .int(w)])
        XCTAssertTrue(d.head.contains("7400 fresh") && d.lines.contains { $0.hasPrefix("qa\t2\t6200") }, d.lines.joined(separator: "\n"))
    }

    // MARK: repeated symptoms (pilot app #15–#22)

    func testRepeatBySameFilesGetsHistoryTestAndDeviceCleanupCriteria() throws {
        let old = try Projects.enqueue(slug, "fix", "Alarm rings twice")
        try DB.workSet(old, ["state": "done"])
        try DB.x("INSERT INTO steps(work_id,project,node,key,state,result) VALUES(?,?,?,?,?,?)", old, slug, "build", "build:0", "done",
                 #"{"files_changed":["App/Alarm.swift"]}"#)
        try DB.x("INSERT INTO wf(work_id,next,state,updated) VALUES(?,?,?,?)", old, "", #"{"build":{"root_cause":"duplicate schedule call"}}"#, now())
        let w = try Projects.enqueue(slug, "fix", "Wake sound plays double")
        XCTAssertTrue(Verification.repeats(w).isEmpty, "no shared terms: not a repeat by symptom")
        let linked = Verification.repeats(w, files: ["App/Alarm.swift", "App/Other.swift"])
        XCTAssertEqual(linked.map { $0["id"].int }, [old])
        XCTAssertEqual(Verification.risk(w, kind: "fix", linked: linked), "high", "second report: one tier up")
        let acc = Workflow.acceptance(["repeat_of": .array(linked)], try XCTUnwrap(DB.work(w)))
        XCTAssertTrue(acc.contains { $0.contains("repo_log search/regex") && $0.contains("#\(old)") })
        XCTAssertTrue(acc.contains { $0.contains("failed before this fix") })
        let cleanup = try XCTUnwrap(acc.first { $0.contains("cleaned up on upgrade") })
        XCTAssertTrue(Verification.inferredMethods(cleanup).contains("real-device"), "device proof: ends in 'needs your check', never simulator-done")
        let brief = Verification.repeatPrompt(linked)
        XCTAssertTrue(brief.contains("believed cause: duplicate schedule call") && brief.contains("App/Alarm.swift"), brief)
        XCTAssertTrue(Verification.repeats(w, files: ["App/A.swift", "App/B.swift", "App/Alarm.swift"]).isEmpty, "under half the files shared")
    }

    /// A finished fix or feature with the files that its build changed.
    private func finished(_ kind: String, _ title: String, _ files: [String] = [], _ payload: JSON = [:]) throws -> Int {
        let id = try Projects.enqueue(slug, kind, title, payload: payload)
        if !files.isEmpty {
            try DB.x("INSERT INTO steps(work_id,project,node,key,state,result) VALUES(?,?,?,?,?,?)", id, slug, "build", "build:0", "done", (["files_changed": J(files)] as JSON).dump())
        }
        try DB.workSet(id, ["state": "done"])
        return id
    }

    /// Nearly every fix of a small app changes its one big file. A fix was linked to every earlier one that had only that file in common.
    func testAFileThatEveryFixChangesMakesNoRepeat() throws {
        let main = "App/Main.swift"
        _ = try finished("fix", "Label is cut off", [main])
        _ = try finished("feature", "Dark colours", [main, "App/Theme.swift"])
        let picker = try finished("fix", "Picker opens slowly", [main])
        let schedule = try finished("fix", "Rings an hour late", [main, "App/Schedule.swift"])
        let w = try Projects.enqueue(slug, "fix", "Cancelled entry stays")
        XCTAssertEqual(Verification.repeats(w, files: [main]).map { $0["id"].int }, [])
        XCTAssertEqual(Verification.repeats(w, files: [main, "App/Schedule.swift"]).map { $0["id"].int }, [schedule])
        XCTAssertEqual(Verification.repeats(w, files: [main, "App/Store.swift", "App/List.swift", "App/Schedule.swift", "App/Row.swift"]).map { $0["id"].int }, [],
                       "one telling file of five")
        // Pilot app #19 and #17 had "alarm" and the big file in common, and the cause: with a telling word, that file counts.
        let again = try Projects.enqueue(slug, "fix", "Picker is empty")
        XCTAssertEqual(Verification.repeats(again, files: [main]).map { $0["id"].int }, [picker])
    }

    func testTheSymptomIsFoundUnderAnyTitle() throws {
        let tone = try finished("fix", "Alarm rings the default tone instead of the recorded voice note")
        let vague = try Projects.enqueue(slug, "fix", "Fix this bug again", payload: ["instructions": "It rings the default tone, not the recorded note."])
        XCTAssertEqual(Verification.repeats(vague).map { $0["id"].int }, [tone])
        _ = try finished("fix", "Fix alarm", [], ["instructions": "It is scheduled an hour late after the clocks change."])
        XCTAssertEqual(Verification.repeats(try Projects.enqueue(slug, "fix", "Alarm label is cut off")).map { $0["title"].s }, [], "one word in common")
    }

    /// After enough reports of one symptom its words are the everyday words of the app.
    func testTheFifthReportInTheSameWordsIsStillARepeat() throws {
        for _ in 0..<4 { _ = try finished("fix", "Alarm rings twice") }
        for title in ["Dark colours", "Bigger buttons"] { _ = try finished("feature", title) }
        let w = try Projects.enqueue(slug, "fix", "The alarm rings twice again")
        XCTAssertEqual(Verification.repeats(w).count, 4)
        XCTAssertEqual(Verification.risk(w, kind: "fix"), "high")
        let correction = try Projects.enqueue(slug, "fix", "The alarm rings twice", payload: ["delivery": "d1"])
        XCTAssertEqual(Verification.risk(correction, kind: "fix"), "low", "a correction repeats nothing")
        XCTAssertFalse(Verification.fixCriteria(correction).contains { $0.contains("earlier attempt") })
    }

    /// pilot app #25 fixed "Alarm rings the default tone on time instead of the recorded voice note". A new feature of the same app shares
    /// its everyday words: it is new work, not that problem coming back.
    func testNewFeatureIsNoRepeatOfAFixThatSharesTheWordsOfTheApp() throws {
        let old = try Projects.enqueue(slug, "fix", "Alarm rings the default tone on time instead of the recorded voice note",
                                       payload: ["acceptance": ["After re-recording a new note, the next alarm plays the new recording from the library"]])
        try DB.workSet(old, ["state": "done"])
        let w = try Projects.enqueue(slug, "feature", "Many alarms, each with its own voice note from a library of recordings",
                                     payload: ["instructions": "Keep the note that is recorded now. An alarm without a note must not stay silent."])
        XCTAssertEqual(Verification.repeats(w).map { $0["id"].int }, [])
        XCTAssertEqual(Verification.risk(w, kind: "feature", linked: Verification.repeats(w)), "low")
        XCTAssertTrue(Verification.historyPrompt(w).contains("#\(old)"), "the builder still hears of the related work")
    }

    /// pilot app #21: the owner reported a problem that had come back, but queued it as a feature.
    func testAProblemQueuedAsAFeatureIsStillARepeat() throws {
        let old = try Projects.enqueue(slug, "fix", "toggling your alarm button launches the popup AlarmKit could not schedule this alarm")
        try DB.workSet(old, ["state": "done"])
        for title in ["toggling your alarm launches popup could not schedule the system alarm. Fix it permanently", "The alarm popup shows again when toggling",
                      "Alarm toggle doesn’t work, popup is back"] {
            let w = try Projects.enqueue(slug, "feature", title)
            XCTAssertEqual(Verification.repeats(w).map { $0["id"].int }, [old], title)
            XCTAssertEqual(Verification.risk(w, kind: "feature", linked: Verification.repeats(w)), "high", title)
            try DB.workSet(w, ["state": "cancelled"])
        }
    }

    /// Pilot app #28 was described with care: the steps, the cause and four criteria. That text shared a few words with every earlier item, and
    /// it was taken for a repeat of five, one of them the feature that had brought the bug in. It cost the dearest model and a check on a phone.
    func testACarefulDescriptionMakesNoRepeat() throws {
        let done = [("fix", "fix preview, record, delete. fix.", ""), ("fix", "the set alarm did not play on time", ""),
                    ("fix", "Clear the old notification at launch even when the alarm is off", "Write a unit test first. Preserve the alarm path and the saved note."),
                    ("fix", "Alarm rings the default tone on time instead of the recorded voice note", "It plays the default tone, not the recorded voice note."),
                    ("feature", "Many alarms, each with its own voice note", "The recorded note saved by the previous version appears as the first note.")]
        for (kind, title, text) in done {
            let id = try Projects.enqueue(slug, kind, title, payload: ["instructions": J(text)])
            try DB.workSet(id, ["state": "done"])
        }
        let w = try Projects.enqueue(slug, "fix", "Recording a voice note while editing one alarm replaces the note of the first alarm", payload: [
            "instructions": "Steps: open the second alarm, choose the default tone, tap Record, stop, Save. The first alarm now plays the new recording. Preview plays the first note.",
            "acceptance": ["A unit test shows that a recorded note is linked to the second alarm after Save.", "A unit test shows that Preview plays the note that was tapped."]])
        XCTAssertEqual(Verification.repeats(w).map { $0["title"].s }, [])
        XCTAssertEqual(Verification.risk(w, kind: "fix"), "low")
        XCTAssertFalse(Verification.similar(w).isEmpty, "the builder still hears of the related work")
        XCTAssertFalse(Verification.fixCriteria(w).contains { $0.contains("earlier attempt") }, "nobody tried to fix this before")
        let back = try Projects.enqueue(slug, "fix", "The default tone rings again, not the recorded note")
        XCTAssertEqual(Verification.repeats(back).map { $0["title"].s }, [done[3].1])
        XCTAssertEqual(Verification.risk(back, kind: "fix"), "high")
        XCTAssertTrue(Verification.fixCriteria(back).contains { $0.contains("earlier attempt") })
    }

    func testRepeatLessonIsSavedOncePerItem() throws {
        let w = try Projects.enqueue(slug, "fix", "Alarm rings twice")
        let s: JSON = ["work_id": .int(w), "repeat_of": [["id": 3, "root_cause": "duplicate schedule"]], "latest_cause": "repeating request left by build 1"]
        Lessons.repeatCase(s, try XCTUnwrap(DB.work(w)), slug)
        let l = try Lessons.list(slug)
        XCTAssertEqual(l.count, 1); XCTAssertTrue(l[0]["text"].s.contains("Real cause: repeating request left by build 1"), l[0]["text"].s)
        Lessons.repeatCase(s, try XCTUnwrap(DB.work(w)), slug)
        XCTAssertEqual(try Lessons.list(slug).count, 1)
    }

    // MARK: studio vs single agent benchmark

    func testBenchQueuesStudioRunReportsAndKeepsNewest() throws {
        try Config.set("bench.keep", 2)
        XCTAssertThrowsError(try Bench.start(project: slug, task: "nope", mode: "studio", provider: nil))
        let r = try Bench.start(project: slug, task: "ui", mode: "studio", provider: nil)
        let w = r["work"].int
        XCTAssertEqual(try DB.work(w)?["title"].s, "[bench] Add a one-button UI change")
        try DB.x("INSERT INTO steps(work_id,project,node,key,state,tokens) VALUES(?,?,?,?,?,?)", w, slug, "build", "build:0", "done", #"{"input":30000,"output":2000}"#)
        try DB.workSet(w, ["state": "done"])
        try Bench.save(Bench.load() + [["id": "s1", "task": "ui", "mode": "single", "state": "done", "fresh": 16000, "wall_s": 60, "device": "?"]])
        try Bench.mark(r["id"].s, "held")
        let t = try Bench.report()
        XCTAssertTrue(t[0].hasPrefix("run\ttask\tmode"))
        XCTAssertTrue(t.contains { $0.hasPrefix(r["id"].s) && $0.contains("\t32k\t") && $0.hasSuffix("held") }, t.joined(separator: "\n"))
        XCTAssertTrue(t.contains { $0.hasPrefix("ui: studio vs a single agent: fresh tokens 2.0x (too few runs to tell: 1 and 1, 3 of each needed)") }, t.joined(separator: "\n"))
        try Bench.save(Bench.load() + [["id": "s2", "task": "ui", "mode": "single"]])
        XCTAssertEqual(Bench.load().map { $0["id"].s }, ["s1", "s2"], "bounded: newest bench.keep runs")
    }

    /// One lucky run decided which way of working was better.
    func testABenchmarkRatioCountsOnlyWhenTheRunsAreApart() {
        XCTAssertEqual(Bench.compare([20, 22, 30], [10, 11, 9]), "2.2x")
        XCTAssertEqual(Bench.compare([9, 11, 10], [20, 30, 22]), "0.5x")
        XCTAssertEqual(Bench.compare([20, 22, 10], [10, 11, 9]), "2.0x (no clear difference: the runs overlap)")
        XCTAssertEqual(Bench.compare([20, 22], [10, 11, 9]), "2.1x (too few runs to tell: 2 and 3, 3 of each needed)")
        XCTAssertNil(Bench.compare([], [10]))
    }

    /// pilot app #27 was taken for a repeat of four fixes that shared "alarm" and "A unit test shows" with it: the dearest model and a check
    /// on a phone for a list that kept a cancelled entry.
    func testTheWordsOfTheAppMakeNoRepeat() throws {
        let done = ["the set alarm did not play on time", "alarm label is cut off", "alarm toggle has the wrong colour", "alarm volume is too low",
                    "the alarm picker opens slowly", "alarm sound list is empty"]
        for title in done {
            let id = try Projects.enqueue(slug, "fix", title, payload: ["acceptance": ["A unit test shows that the alarm is right."]])
            try DB.workSet(id, ["state": "done"])
        }
        let w = try Projects.enqueue(slug, "fix", "Cancelling a new alarm still keeps it", payload: ["acceptance": ["A unit test shows that a cancelled alarm is not saved."]])
        XCTAssertEqual(Verification.repeats(w).map { $0["title"].s }, [])
        let again = try Projects.enqueue(slug, "fix", "the alarm did not go off on time again")
        XCTAssertEqual(Verification.repeats(again).map { $0["title"].s }, [done[0]])
    }

    /// The account's plan lacked the deep model: two failed runs, and the work stood still.
    func testAModelThatTheAccountLacksIsReplacedAtOnce() throws {
        let error = "The 'gpt-5.6-sol' model is not supported when using Codex with a ChatGPT account."
        XCTAssertTrue(Models.isRefusal(error))
        XCTAssertFalse(Models.isRefusal("The data model test failed: Alarm not found in store.swift, 3 other tests passed; this path is not supported on macOS"))
        let c = Models.Choice(), deep = Models.model("codex", "deep", c), standard = Models.model("codex", "standard", c)
        try Models.refuse("codex", deep)
        XCTAssertEqual(Models.model("codex", "deep", c), standard)
        XCTAssertNotEqual(Models.model("claude", "deep", c), standard)
        try DB.kvChange("models_refused") { $0["codex/\(deep)"] = .double(now() - 8 * 86400) }
        XCTAssertEqual(Models.model("codex", "deep", c), deep)
    }
}
