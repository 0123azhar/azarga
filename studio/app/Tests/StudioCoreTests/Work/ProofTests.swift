// Proof gate: per-criterion evidence, hardware runs with runtime probes, the evidence audit, per-check owner answers and the
// learned stages. Hardware is simulated through kv `sim_device_run` (workflow.checks = sim).
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class ProofTests: WorkflowBase {
    func state(_ w: Int) throws -> JSON { try XCTUnwrap(JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s)) }

    /// What the scheduler does with a blocked run, so the item shows up among the owner's decisions.
    func markBlocked(_ w: Int) throws { try DB.workSet(w, ["state": "blocked", "blocker": try state(w)["blocked"].s]) }

    /// For one kind of device, which the simulated run shows: a camera seen on an iPhone says nothing about the iPad (`CaptureTests`).
    let camera: JSON = ["instructions": "Show the camera preview", "acceptance": ["Camera preview shows the live feed"], "platform": "ios"]

    func testDeviceAssertionsReachRepairDespiteSigningTextInLog() {
        let log = "Device \"iPad\" isn't registered in your developer account."
        let failures = ["testDisable(): XCTAssertTrue failed - alarm remained scheduled",
                        "testRearm(): XCTAssertNil failed - fallback was used"]
        XCTAssertFalse(Apple.blockerOf(log).isEmpty)
        XCTAssertTrue(Apple.blockerOf(log, tests: ["failed": 2, "failures": J(failures)]).isEmpty)
        let findings = DeviceRun.findings(["result": "fail", "test_failures": J(failures)])
        XCTAssertEqual(findings.map { $0["detail"].s }, failures)
    }

    /// Pilot app #28: 124 tests passed on the tablet and 3 failed, and the owner was told to repair the signing. A build that is signed says so
    /// in its log ("Provisioning Profile: …"), and the tests failed with words of their own instead of XCTAssert.
    func testAFailureSeenOnADeviceIsNoSigningProblem() {
        let signed = "    Signing Identity:     \"Apple Development: A B\"\n    Provisioning Profile: \"iOS Team Provisioning Profile: *\"\n"
        let ran = signed + "Test.swift:9: error: -[T testDoor] : failed - The door is locked\nTest Case '-[T testDoor]' failed (5.0 seconds).\nTest Case '-[T testB]' passed (0.1 seconds).\n"
        let tests: JSON = ["passed": 1, "failed": 1, "failures": ["testDoor(): failed - The door is locked"]]
        XCTAssertEqual(Apple.blockerOf(ran + "** TEST FAILED **", tests: tests), "")
        XCTAssertTrue(Apple.blockerOf(ran + "error: Lost connection: the device was locked", tests: tests).hasPrefix("Unlock"), "it stopped the rest of the tests")
        XCTAssertEqual(Apple.blockerOf(signed + "App.swift:3: error: cannot find 'x' in scope"), "", "a build that does not compile")
        for real in ["error: No profiles for 'a.b' were found", "error: \"App\" requires a provisioning profile.", "error: Provisioning profile \"X\" doesn't include the device"] {
            XCTAssertTrue(Apple.blockerOf(signed + real).hasPrefix("Signing"), real)
        }
    }

    /// Macs log "Unable to get remoteObjectProxy, error: …" in nearly every test run. An agent was told to repair that, and it took the place of
    /// the real error in the summary. The compiler also repeats each error below the line of code it is about.
    func testWhatARunningAppLogsIsNoError() {
        let log = """
        2026-11-17 18:25:06.153090+0800 Sample[25576:3318775] [Connection] Unable to get remoteObjectProxy, error: Error Domain=NSCocoaErrorDomain Code=4097
        /a/App/View.swift:12:5: error: cannot find 'x' in scope
        12 |     x.reload(error: nil)
           |     `- error: cannot find 'x' in scope
        2026-11-17 18:25:07.000000+0800 Sample[25576:3318775] Fatal error: Index out of range
        /a/Tests/T.swift:9: error: -[T testA] : XCTAssertEqual failed: ("1") is not equal to ("2")
        ** TEST FAILED **
        """
let found = Apple.errorsOf(log), ends = ["cannot find 'x' in scope", "Fatal error: Index out of range", "is not equal to (\"2\")", "** TEST FAILED **"]
        XCTAssertEqual(found.count, ends.count, found.joined(separator: "\n"))
        for (line, end) in zip(found, ends) { XCTAssertTrue(line.hasSuffix(end), line) }
    }

    /// Pilot app #28 asked its owner to "prove the reported behavior works; do not merely hide an error, swallow a failure …".
    func testTheOwnerIsAskedInTheWordsOfTheReport() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let rule = Verification.fixCriteria(0)[1], w: JSON = ["id": 0, "kind": "fix", "title": "The second photo replaces the first"]
        func needs(_ method: String, _ passed: Bool = false) -> [JSON] {
            Proof.requirements(w, ["The list is sorted.", rule], ["acceptance_checks": [["criterion": J(rule), "method": J(method), "passed": .bool(passed), "evidence": "Add two photos, then open the first."]]])
        }
        let asked = needs("real-device")
        XCTAssertEqual(asked.map { $0["id"].s }, ["AC0", "AC1", "AC2"])
        XCTAssertEqual(asked[0]["criterion"], w["title"])
        XCTAssertEqual(asked[0]["needs"], J(["real-device"]))
        XCTAssertEqual(asked[2]["needs"], J(["automated"]), "no person can answer the studio's own rule")
        XCTAssertEqual(needs("automated", true).map { $0["id"].s }, ["AC1", "AC2"])

        // Two rules, one of them seen: the other one still has to be. And the audit can send the question to a person.
        let other = Verification.fixCriteria(0)[0]
        func check(_ text: String, _ passed: Bool, _ evidence: String) -> JSON { ["criterion": J(text), "method": "real-device", "passed": .bool(passed), "evidence": J(evidence)] }
        for seen in [[check(rule, false, "Open it."), check(other, true, "Seen.")], [check(other, true, "Seen."), check(rule, false, "Open it.")]] {
            XCTAssertEqual(Proof.requirements(w, [rule, other], ["acceptance_checks": .array(seen)])[0]["qa"]["evidence"], "Open it.")
        }
        let both = Proof.requirements(w, [rule, other], ["acceptance_checks": [check(rule, false, "Open it."), check(other, false, "Close it.")]])
        XCTAssertEqual(both[0]["qa"]["evidence"], "Open it. Close it.")
        XCTAssertEqual(Proof.requirements(w, ["The list is sorted."], [:], extraOwner: ["AC0"])[0]["needs"], J(["real-device", "owner"]))
        let check = Proof.quickChecks(try Proof.ledger(w, criteria: [rule], report: ["gaps_only": true, "acceptance_checks": [["criterion": J(rule), "method": "real-device", "passed": false,
                                                                                    "evidence": "Add two photos, then open the first."]]], candidate: "c"))[0]
        XCTAssertEqual([check["id"].s, check["check"].s, check["how"].s], ["AC0", w["title"].s, "Add two photos, then open the first."])
    }

    /// A reviewer's draft of a test fails on the phone, or passes there: neither says anything about the finished build.
    func testWhatAnAgentTriesOnADeviceIsNoProof() throws {
        let w = try XCTUnwrap(DB.work(try Projects.enqueue(slug, "feature", "Camera preview")))
        let report: JSON = ["acceptance_checks": [["criterion": "The camera shows a preview.", "method": "real-device", "passed": false, "evidence": "not seen"]]]
        for result in ["fail", "pass"] {
            for (kind, check, said) in [("simulator", "test", "pass"), ("real-device", "agent-test", result)] {
                try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,result) VALUES(?,?,'c',?,?,?,?)", slug, w["id"], kind, check, kind, said)
            }
            let item = try Proof.ledger(w, criteria: ["The camera shows a preview."], report: report, candidate: "c")["items"][0]
            XCTAssertEqual([item["status"].s, item["missing"][0].s], ["missing", "real-device"], result)
        }
    }

    func testLaterBuildKeepsCandidateTestEvidence() throws {
        let wid = try Projects.enqueue(slug, "fix", "Check sorting")
        let work = try XCTUnwrap(DB.work(wid))
        let report: JSON = ["acceptance_checks": [["criterion": "AC1: Sort entries", "passed": true]]]
        func evidence(_ kind: String, _ check: String, _ result: String) throws {
            try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,result) VALUES(?,?,?,?,?,?,?)",
                     slug, wid, "candidate", kind, check, kind, result)
        }
        func ledger() throws -> JSON { try Proof.ledger(work, criteria: ["Sort entries"], report: report, candidate: "candidate") }
        try evidence("simulator", "test", "fail")
        try evidence("build-only", "build", "pass")
        XCTAssertFalse(try ledger()["checks_pass"].truthy)
        try evidence("simulator", "test", "pass")
        try evidence("build-only", "build", "pass")
        XCTAssertTrue(try ledger()["items"][0]["proof"]["automated"].s.contains("simulator test"))
    }

    /// Work 23: AC2 lacked only automated proof (QA did not pass it). The owner answered "Works", but that could never count and
    /// no check was offered for it, so the item stayed blocked on "AC2 (owner confirms)" forever.
    func testOwnerConfirmsSettlesACriterionMissingOnlyAutomatedProof() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let wid = try Projects.enqueue(slug, "fix", "Clear the legacy request")
        let work = try XCTUnwrap(DB.work(wid))
        let report: JSON = ["acceptance_checks": [["criterion": J("AC1: \(Self.ac2)"), "passed": false, "method": "simulator", "evidence": "needs AlarmKit"]]]
        func evidence(_ kind: String, _ check: String, _ result: String) throws {
            try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,result) VALUES(?,?,?,?,?,?,?)",
                     slug, wid, "candidate", kind, check, kind, result)
        }
        func ledger() throws -> JSON { try Proof.ledger(work, criteria: [Self.ac2], report: report, candidate: "candidate") }
        try evidence("simulator", "test", "pass")
        try evidence("real-device", "install+launch", "pass")
        XCTAssertEqual(try ledger()["items"][0]["missing"], J(["automated"]))
        XCTAssertEqual(Proof.quickChecks(try ledger()).map { $0["id"].s }, ["AC1"], "the owner is offered the check")
        try evidence("owner-observed", "AC1", "pass")
        let done = try ledger()
        XCTAssertTrue(done["proven"].truthy, done.dump())
        XCTAssertTrue(try ledger()["items"][0]["proof"]["automated"].s.hasPrefix("owner confirms"))
    }

    /// Pilot app #28: a criterion of the studio's own fell away, the ones after it moved up, and QA's pass for the old AC2 proved the new AC2,
    /// which QA had failed. The owner's answers are kept by number as well.
    func testAVerdictStaysWithItsCriterionWhenTheNumbersMove() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let wid = try Projects.enqueue(slug, "fix", "Clear the request"), work = try XCTUnwrap(DB.work(wid))
        let old = ["The list is sorted.", "The cause is named.", "A test failed before the fix."], new = [old[0], old[2]]
        func check(_ text: String, _ passed: Bool) -> JSON { ["criterion": J(text), "passed": .bool(passed), "method": "automated", "evidence": "seen"] }
        let report: JSON = ["acceptance_checks": [check("AC1: sorted, yes", true), check("AC2", true), check("AC3: \(old[2])", false)]]
        try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,result) VALUES(?,?,'c','simulator','test','simulator','pass')", slug, wid)
        func missing(_ criteria: [String], _ report: JSON) throws -> [String] {
            try Proof.ledger(work, criteria: criteria, report: report, candidate: "c")["items"].arr.filter { $0["status"].s != "proven" }.map { $0["criterion"].s }
        }
        let named: JSON = ["acceptance_checks": Proof.named(report, old)]
        XCTAssertEqual(named["acceptance_checks"].arr.map { $0["criterion"].s }, old, "the numbers are right when the report comes in")
        XCTAssertEqual(try missing(old, named), [old[2]])
        XCTAssertEqual(try missing(new, named), [old[2]])
        XCTAssertEqual(try missing(new, report), new, "a report that an earlier version saved: its numbers prove nothing")
        XCTAssertEqual(try missing([old[0], "Something new."], named), ["Something new."], "QA never saw it")

        _ = try Verification.recordOwner(work, candidate: "c", passed: true, detail: "", checks: [old[1]], checkId: "AC2")
        XCTAssertEqual(try missing(new, named), [old[2]], "the owner answered another question")
        _ = try Verification.recordOwner(work, candidate: "c", passed: true, detail: "", checks: [old[2]], checkId: "AC3")
        XCTAssertEqual(try missing(new, named), [])
    }

    /// Pilot app #28 asked: "… tap Record voice note, stop, tap Save. The recording".
    func testAQuestionEndsWithASentence() throws {
        XCTAssertEqual(Proof.sentences(" Open it. See 3.5 MB. "), "Open it. See 3.5 MB.")
        XCTAssertEqual(Proof.sentences("Open it. It is 3.5 MB large.", 16), "Open it.")
        XCTAssertEqual(Proof.sentences("The title\nSteps: tap Add", 15), "The title")
        XCTAssertEqual(Proof.sentences("Is it there? Yes", 12), "Is it there?")
        XCTAssertEqual(Proof.sentences("Nothing ends here", 7), "Nothing…")
        let run = "The alarm rings twice\n" + String(repeating: "tap Add, then Save, ", count: 40)       // only the title is a whole one
        XCTAssertTrue(Proof.sentences(run).hasPrefix("The alarm rings twice\ntap Add"), Proof.sentences(run))
        XCTAssertTrue(Proof.sentences(run).hasSuffix("…"))
        let steps = String(repeating: "Tap the button once more. ", count: 14), w: JSON = ["id": 0, "kind": "fix", "title": "The alarm rings twice", "payload": ["instructions": J(steps + "Expected: it rings once, and " + steps)]]
        let asked = Proof.quickChecks(try Proof.ledger(w, criteria: [], report: [:], candidate: "c"))[0]["check"].s
        XCTAssertTrue(asked.hasPrefix("The alarm rings twice\nTap the button") && asked.hasSuffix("once more."), asked)
    }

    /// The owner is shown the first sentences of a criterion, and those are recorded with the answer.
    func testAnAnswerToALongCriterionSettlesNoOther() throws {
        let wid = try Projects.enqueue(slug, "feature", "Export"), work = try XCTUnwrap(DB.work(wid))
        let start = "With an account that has " + String(repeating: "one more shared list and ", count: 20), long = [start + "no picture", start + "a picture"]
        try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,result) VALUES(?,?,'c','simulator','test','simulator','pass')", slug, wid)
        func proven(_ criteria: [String]) throws -> [Bool] {
            try Proof.ledger(work, criteria: criteria, report: [:], candidate: "c")["items"].arr.map { $0["status"].s == "proven" }
        }
        for shown in [long[0].cut(240), Proof.sentences(long[0])] {               // an answer that an earlier version recorded, and one of today
            try DB.x("DELETE FROM evidence WHERE kind='owner-observed'")
            _ = try Verification.recordOwner(work, candidate: "c", passed: true, detail: "", checks: [shown], checkId: "AC1")
            XCTAssertEqual(try proven(long), [true, false], "nobody was asked about the second one")
            XCTAssertEqual(try proven(["Something else.", long[0]]), [false, true], "alone, its words are enough")
        }
    }

    func testPassingProbeOnHardwareProvesTheCriterionWithoutTheOwner() throws {
        try DB.kvSet("sim_device_run", [["result": "pass", "probes": [["id": try ofNextItem("AC1"), "pass": true, "detail": "preview frames at 30 fps"]]]])
        let w = try Projects.enqueue(slug, "feature", "Camera preview", payload: camera)
        let out = try Workflow.run(w)
        XCTAssertEqual(out["verification"]["status"].s, "passed", out.dump())
        XCTAssertEqual(out["device_run"]["result"].s, "pass")
        XCTAssertNotNil(try steps(w)["audit:0"], "probe-made proof is audited by an independent agent")
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='runtime' AND check_name='AC1' AND result='pass' AND commit_sha=?",
                                 w, out["candidate_sha"].s), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='owner-observed'", w), 0)
        let lines = Proof.lines(try Proof.report(w)).joined(separator: "\n")
        XCTAssertTrue(lines.contains("AC1 proven") && lines.contains("real-device: probe"), lines)
    }

    /// Pilot app #35: "AC1: a recorded note can be played" was proven by a probe that an item of the day before had left in the app under its own
    /// "AC1": "Main screen shows No alarm is on".
    func testAProbeOfAnEarlierItemProvesNothing() throws {
        try Config.set("proof.audit", "off")
        try DB.kvSet("sim_device_run", [["result": "pass", "probes": [["id": "AC1", "pass": true, "detail": "the main screen is empty"],
                                                                      ["id": "W7000.AC1", "pass": true, "detail": "the list is sorted"]]]])
        let w = try Projects.enqueue(slug, "feature", "Camera preview", payload: camera)
        assertBlocked(w)
        let l = try Proof.report(w)
        XCTAssertEqual(l["items"][0]["missing"].strings, ["real-device"], l.dump())
        XCTAssertEqual(try DB.q("SELECT check_name FROM evidence WHERE work_id=? AND kind='runtime' ORDER BY id", w).map { $0["check_name"].s }, ["unnumbered AC1", "W7000.AC1"], "what they saw is kept")
        // Nor does it speak against this item's criterion, but what fails on hardware is still repaired.
        let failed = try DeviceRun.record(try XCTUnwrap(DB.project(slug)), w, device: "Sample", target: "iphone (iPhone 17)", alive: true, seconds: 1, console: "",
                                          probes: [["id": "AC1", "pass": false, "detail": "no list"], ["id": J("W\(w).AC1"), "pass": true, "detail": "frames"]], crash: nil, log: "")
        XCTAssertEqual(failed["result"].s, "fail")
        XCTAssertEqual(failed["probes"].arr.map { $0["id"].s }, ["unnumbered AC1", "AC1"])
        XCTAssertEqual(DeviceRun.findings(failed).map { $0["title"].s }, ["Runtime probe unnumbered AC1 failed on Sample"])
        XCTAssertTrue(Proof.probeHint(["id": 35], try XCTUnwrap(DB.project(slug)), camera["acceptance"].strings).contains("StudioProbe.check(\"W35.AC1\""))
    }

    func testCrashOnHardwareIsDebuggedAndTheProvenFixBecomesALesson() throws {
        try Config.set("proof.audit", "off")
        try DB.kvSet("sim_device_run", [["result": "fail", "crash": "EXC_BAD_ACCESS SIGSEGV at App`CameraModel.start()",
                                          "probes": [["id": try ofNextItem("AC1"), "pass": false, "detail": "capture session never started"]]],
                                         ["result": "pass", "probes": [["id": try ofNextItem("AC1"), "pass": true, "detail": "frames arriving"]]]])
        var asked: [String] = []
        Providers.simAsked = { asked.append($0.prompt) }
        defer { Providers.simAsked = nil }
        let w = try Projects.enqueue(slug, "feature", "Camera preview", payload: camera)
        let out = try Workflow.run(w)
        XCTAssertEqual(out["verification"]["status"].s, "passed", out.dump())
        XCTAssertNotNil(try steps(w)["debug:1"])
        let repair = asked.filter { $0.contains("compact repair pass") }
        XCTAssertEqual(repair.map { $0.contains("StudioProbe.check(\"W\(w).AC1\"") }, [true], "it did not build the app, so it has not heard how a probe is named")
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='real-device' AND check_name='crash' AND result='fail'", w), 1)
        let lessons = try Lessons.list(slug)
        XCTAssertTrue(lessons.contains { $0["text"].s.contains("Symptom (device)") && $0["text"].s.contains("Proven by: ran") }, "\(lessons)")
        XCTAssertTrue(try DB.kvGet(Learn.examplesKey).arr.contains { $0["src"].s == "device" && $0["t"].s == "Camera preview shows the live feed" })
    }

    func testOneOwnerAnswerCoversAllDisplayedChecks() throws {
        let criteria = (1...4).map { "The alarm rings on time for preset \($0)" }
        let w = try Projects.enqueue(slug, "feature", "Add presets", payload: ["acceptance": J(criteria)])
        assertBlocked(w)
        try markBlocked(w)
        let before = try steps(w)
        let item = try XCTUnwrap(try Decide.items().first { $0["work"]["id"].int == w })
        for c in criteria { XCTAssertTrue(item["text"].s.contains(c)) }
        XCTAssertEqual(try state(w)["verification"]["ids"].strings, ["AC1", "AC2", "AC3", "AC4"])
        _ = try Decide.apply(item, Decide.verified, actor: "test")
        XCTAssertEqual(try Workflow.run(w)["verification"]["status"].s, "passed")
        XCTAssertEqual(try steps(w), before)
    }

    /// Missing proof no longer starts debug rounds, but a check that still fails at the candidate is a defect: it must not end
    /// as an owner checklist that no answer can settle ("owner confirms" needs passing checks).
    func testChecksStillFailingAtTheCandidateGoToDebugNotTheOwner() throws {
        let w = try Projects.enqueue(slug, "feature", "Sort entries", payload: ["acceptance": ["Entries are sorted by name"]])
        let done = try Workflow.run(w)
        XCTAssertEqual(done["verification"]["status"].s, "passed")
        let candidate = done["candidate_sha"].s
        try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,result,summary,commit_sha) VALUES(?,?,?,?,?,?,?,?,?)",
                 now(), slug, w, "simulated", "xcode.test", "sim", "fail", "simulated check: fail", candidate)
        var st = try state(w)
        st["gate_checks"] = J(candidate)                          // the gate already ran the checks at this commit
        st["verification"] = .null
        try Workflow.save(w, "acceptance_gate", st)
        _ = try? Workflow.run(w)
        let keys = try steps(w).keys.sorted()
        XCTAssertTrue(keys.contains { $0.hasPrefix("debug") }, keys.joined(separator: ","))
        XCTAssertNotEqual(try state(w)["verification"]["status"].s, "human-needed")
    }

    func testOwnerAnswersEachQuickCheckSeparately() throws {
        let w = try Projects.enqueue(slug, "fix", "Wake-up alarm", payload: ["instructions": "Fix the wake-up alarm", "acceptance": [
            "The alarm rings at the set time while the phone is locked and its sound is set to silent", "The notification banner appears on the lock screen", "Snooze length is saved in settings"]])
        assertBlocked(w)
        XCTAssertEqual(try state(w)["verification"]["ids"].strings, ["AC1", "AC2"])
        XCTAssertTrue((try DB.work(w)?["next_action"].s ?? "").contains("2. [AC2] The notification banner appears on the lock screen"))
        try markBlocked(w)
        let item = try XCTUnwrap(try Decide.items().first { $0["work"]["id"].int == w })
        let fails = try XCTUnwrap(item["options"].strings.first { $0.hasPrefix(Decide.failsPrefix + "AC2") })
        XCTAssertTrue(item["options"].strings.contains { $0.hasPrefix(Decide.failsPrefix + "AC1 — The alarm rings") && $0.hasSuffix("…") }, "a shortened check says so")
        XCTAssertTrue(try Decide.apply(item, fails, actor: "test").contains("AC2 still fails"))
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='owner-observed' AND check_name='AC1' AND result='pass'", w), 1)
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='owner-observed' AND check_name='AC2' AND result='fail'", w), 1)
        let said = try DB.q("SELECT target, summary FROM evidence WHERE work_id=? AND kind='owner-observed' ORDER BY id", w)
        XCTAssertTrue(said[0]["summary"].s.hasPrefix("owner confirms: The alarm rings at the set time"), "\(said)")
        XCTAssertFalse(said.contains { ($0["summary"].s + $0["target"].s).contains("physical device") }, "nobody said where they looked: \(said)")
        assertBlocked(w)                                          // debugged, then asked again: the old answers were for the old commit
        XCTAssertNotNil(try steps(w)["debug:1"])
        XCTAssertEqual(try state(w)["verification"]["ids"].strings, ["AC1", "AC2"])
        try Workflow.ownerVerification(w, passed: true, actor: "test")
        XCTAssertEqual(try Workflow.run(w)["verification"]["status"].s, "passed")
    }

    /// Work 22: the owner verified on the phone, but the run was stopped by the token budget, so only retry/cancel were offered.
    /// Works / Fails ACn are offered whatever the block reason, and owner proof that completes the ledger closes the work at the
    /// zero-token gate: no device run, no audit, no other model step.
    func testOwnerCanAnswerChecksWhenBlockedForAnotherReasonAndThatClosesTheWork() throws {
        try Config.set("proof.audit", "always")
        let w = try Projects.enqueue(slug, "fix", "Wake-up alarm", payload: ["instructions": "Fix the wake-up alarm", "acceptance": [
            "The alarm rings at the set time while the phone is locked", "The notification banner appears on the lock screen"]])
        assertBlocked(w)
        var st = try state(w)
        st["blocked"] = "token budget: work #\(w) used its 400k-token limit"
        st["audit"] = .null                                       // stopped before its audit
        try DB.x("UPDATE wf SET state=? WHERE work_id=?", st.dump(), w)
        try markBlocked(w)
        let before = try DB.q("SELECT key FROM steps WHERE work_id=?", w).count
        let item = try XCTUnwrap(try Decide.items().first { $0["work"]["id"].int == w })
        let opts = item["options"].strings
        XCTAssertEqual(opts.first, Decide.verified, "\(opts)")
        XCTAssertTrue(opts.contains { $0.hasPrefix(Decide.failsPrefix + "AC2") } && opts.contains(Decide.retry) && opts.contains(Decide.cancel), "\(opts)")
        _ = try Decide.apply(item, Decide.verified, actor: "test")
        XCTAssertEqual(try state(w)["owner_proven"].s, try state(w)["verification"]["commit"].s)
        XCTAssertEqual(try Workflow.run(w)["verification"]["status"].s, "passed")
        XCTAssertEqual(try DB.q("SELECT key FROM steps WHERE work_id=?", w).count, before, "no model step after owner proof")
    }

    /// The owner clicked "it works" by mistake, and the Undo of the first seconds was over (or did not exist yet). A second run changed nothing: the
    /// answer still counted.
    func testAnAnswerOnRecordCanBeTakenBack() throws {
        let w = try Projects.enqueue(slug, "fix", "Alarm did not ring on time", payload: ["acceptance": ["A system alarm rings at the set time on an iPhone"]])
        assertBlocked(w)
        XCTAssertFalse(AppState.updateWork(w, action: "ask-again")["ok"].truthy, "nothing to take back yet")
        try Workflow.ownerVerification(w, passed: true, actor: "test")
        XCTAssertEqual(try Workflow.run(w)["verification"]["status"].s, "passed")
        try DB.workSet(w, ["state": "done"])
        func listed() throws -> Bool { try AppState.apps(git: false).flatMap { $0["work"].arr }.first { $0["id"].int == w }?["confirmed"].truthy ?? false }
        XCTAssertTrue(try listed())
        let fact = try Rag.ingestText("shared", "lesson:fact-work-\(w)", "Platform fact: a system alarm rings through silent mode", "lesson", title: "lesson", ttlDays: 30)
        XCTAssertEqual(fact, "added")
        for (round, proof) in [(1, Lessons.byOwner), (2, "ran 20s on a phone without a crash")] {
            _ = try Rag.ingestText("project:\(slug)", "lesson:work-\(w)-\(round)", "Symptom (owner): silent \(round)\nCause: no permission\nFix: ask\nProven by: \(proof)", "lesson", title: "lesson", ttlDays: 30)
        }

        let r = AppState.updateWork(w, action: "ask-again")
        XCTAssertTrue(r["ok"].truthy && r["message"].s.contains("asks you again"), r.dump())
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued"); XCTAssertFalse(try listed())
        assertBlocked(w)
        let st = try state(w)
        XCTAssertEqual(st["verification"]["ids"].strings, ["AC1"], st.dump())
        XCTAssertNil(try steps(w)["debug:1"], "a question, not a fault")
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='owner-withdrawn' AND result='withdrawn'", w), 1, "the record stays")
        XCTAssertEqual(try Lessons.list(slug).map { $0["source"].s }.filter { $0.contains("work-\(w)") }, ["lesson:work-\(w)-2"], "what only that answer had proven")
        try Workflow.ownerVerification(w, passed: true, actor: "test")
        XCTAssertEqual(try Workflow.run(w)["verification"]["status"].s, "passed")
    }

    func testNonProofBlockWithoutAnyBuildOffersOnlyRetry() throws {
        let w = try Projects.enqueue(slug, "fix", "Wake-up alarm", payload: ["acceptance": ["The alarm rings while the phone is locked"]])
        try DB.x("INSERT INTO wf(work_id,next,state,updated) VALUES(?,?,?,?)", w, "build", (["work_id": J(w), "blocked": "token budget"] as JSON).dump(), now())
        try DB.workSet(w, ["state": "blocked", "blocker": "token budget"])
        XCTAssertNil(try Workflow.ownerPending(w))
        XCTAssertEqual(try XCTUnwrap(try Decide.items().first { $0["work"]["id"].int == w })["options"].strings, [Decide.retry, Decide.cancel, Decide.later])
        XCTAssertThrowsError(try Workflow.ownerVerification(w, passed: true, actor: "test"))
    }

    func testAuditCanSendAProbeProvenCriterionToTheOwner() throws {
        let audit: JSON = ["audit": ["verdict": "not-proven", "summary": "a frame counter is not a visible preview",
                                     "items": [["id": "AC1", "proven": false, "next": "owner-check", "reason": "only a person can see the preview"]]]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": audit], "codex": ["used_pct": 30, "data": audit]])
        try DB.kvSet("sim_device_run", [["result": "pass", "probes": [["id": try ofNextItem("AC1"), "pass": true, "detail": "frames counted"]]]])
        let w = try Projects.enqueue(slug, "feature", "Camera preview", payload: camera)
        assertBlocked(w)
        let st = try state(w)
        XCTAssertEqual(st["audit_owner"].strings, ["AC1"])
        XCTAssertEqual(st["verification"]["ids"].strings, ["AC1"])
        XCTAssertTrue(st["blocked"].s.contains("AC1 (owner check)"), st["blocked"].s)
        try Workflow.ownerVerification(w, passed: true, actor: "test")
        let out = try Workflow.run(w)
        XCTAssertEqual(out["verification"]["status"].s, "passed")
        XCTAssertNil(try steps(w)["audit:1"], "the same commit is not audited twice")
    }

    func testBlockedDeviceRunAsksTheOwnerAndTryAgainRunsItAgain() throws {
        try Config.set("proof.audit", "off")
        try DB.kvSet("sim_device_run", [["result": "blocked", "blocker": "Unlock the device and keep it awake, then resume."],
                                         ["result": "pass", "probes": [["id": try ofNextItem("AC1"), "pass": true, "detail": "frames arriving"]]]])
        let w = try Projects.enqueue(slug, "feature", "Camera preview", payload: camera)
        assertBlocked(w)
        XCTAssertTrue((try DB.work(w)?["next_action"].s ?? "").contains("Unlock the device"))
        try markBlocked(w)
        let item = try XCTUnwrap(try Decide.items().first { $0["work"]["id"].int == w })
        XCTAssertTrue(item["options"].strings.contains(Decide.retry))
        _ = try Decide.apply(item, Decide.retry, actor: "test")
        XCTAssertEqual(try Workflow.run(w)["verification"]["status"].s, "passed")
    }

    func testGateRunsMissingChecksItselfAndCountsThemForTheCandidate() throws {
        let w = try Projects.enqueue(slug, "fix", "Alarm did not ring on time", payload: ["acceptance": ["A system alarm rings at the set time on an iPhone"]])
        assertBlocked(w)
        try DB.x("DELETE FROM evidence WHERE work_id=? AND kind='simulated'", w)     // e.g. reopened after a hand fix
        try Workflow.ownerVerification(w, passed: true, actor: "test")
        let out = try Workflow.run(w)
        XCTAssertEqual(out["verification"]["status"].s, "passed", out.dump())
        XCTAssertNil(try steps(w)["debug:1"], "a passing re-check is proof, not a reason to debug")
        XCTAssertEqual(try count("SELECT COUNT(*) n FROM evidence WHERE work_id=? AND kind='simulated' AND commit_sha=?", w, out["candidate_sha"].s), 1)
    }

    func testLearnedNeedsClassifierLearnsFromHardwareResults() throws {
        let owner = try XCTUnwrap(Learn.needs("A chime is audible when the countdown finishes"))   // known words, new combination
        XCTAssertGreaterThan(owner.owner, 0.5)
        let none = try XCTUnwrap(Learn.needs("The list sorts items by name"))
        XCTAssertLessThan(none.device, 0.5)
        let text = "Pairing with the heart-rate strap survives a relaunch"
        let before = Learn.needs(text)?.device ?? 0
        Learn.label(text, device: true, owner: false, weight: 1, source: "device")
        let after = try XCTUnwrap(Learn.needs(text)).device
        XCTAssertGreaterThan(after, max(before, 0.6))
        try Config.set("learn.needs.enabled", false)
        XCTAssertNil(Learn.needs(text))
    }

    func testLearnedRoutingMovesUpOnlyWithSameBucketSupport() throws {
        try Config.set("learn.routing.min_samples", 10)
        try Config.set("learn.routing.min_support", 8)
        let w = try Projects.enqueue(slug, "feature", "Add a settings screen")
        let wj = try XCTUnwrap(try DB.work(w))
        let (spec, _) = try Experts.pickSpecialist("build", p["kind"].s, p["platforms"].strings)
        let tier = Experts.specialist(spec)!.tier, up = Experts.tiers[(Experts.tiers.firstIndex(of: tier) ?? 1) + 1]
        func seed(_ verifiedAt: String) throws {
            try DB.x("DELETE FROM routing")
            for prov in Providers.names() {
                let c = Models.choice(wj, spec, project: p)
                for (t, ok) in [(tier, verifiedAt == tier), (up, verifiedAt == up)] {
                    for _ in 0..<12 {
                        try DB.x("INSERT INTO routing(ts,work_id,project,node,inputs,specialist,provider,model,reason,scores,outcome) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                                 now(), w, slug, "build", (["kind": "build", "risk": "low", "platforms": p["platforms"]] as JSON).dump(), spec, prov,
                                 Models.model(prov, t, c), "seed", "{}", ok ? "verified" : "rejected")
                    }
                }
            }
        }
        try seed(up)
        let (r, _) = try Experts.route(w, "build", "build")
        XCTAssertEqual(r?["tier"].s, up, r?["reason"].s ?? "")
        XCTAssertTrue((r?["reason"].s ?? "").contains("learned P(verified)"))
        let inputs = try XCTUnwrap(JSON.parse(try DB.one("SELECT inputs FROM routing WHERE id=?", r?["id"])!["inputs"].s))
        XCTAssertGreaterThanOrEqual(inputs["learned_support"][r?["provider"].s ?? ""].int, 8)
        try seed(tier)
        let (r2, _) = try Experts.route(w, "build", "build")
        XCTAssertEqual(r2?["tier"].s, tier, r2?["reason"].s ?? "")
    }

    func testProbeLinesAndCrashSignature() throws {
        let text = "noise\nSTUDIO_PROBE {\"id\":\"ac2\",\"pass\":false,\"detail\":\"permission denied\",\"run\":\"r1\"}\n"
            + "STUDIO_PROBE {\"id\":\"AC3\",\"pass\":true,\"run\":\"another-run\"}\nSTUDIO_PROBE {\"id\":\"AC2\",\"pass\":true,\"run\":\"r1\"}\n"
        let probes = Proof.parseProbes(text, run: "r1")
        XCTAssertEqual(probes.map { $0["id"].s }, ["AC2"])
        XCTAssertTrue(probes[0]["pass"].truthy, "the newest result of a check counts")
        let ips = "{\"app_name\":\"Demo\",\"bug_type\":\"309\"}\n" + #"{"exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"asi":{"libswiftCore.dylib":["Fatal error: Index out of range"]},"faultingThread":0,"threads":[{"frames":[{"imageIndex":1,"symbol":"Model.load()"},{"imageIndex":0,"symbol":"start"}]}],"usedImages":[{"name":"dyld"},{"name":"Demo"}]}"#
        let sig = try XCTUnwrap(DeviceRun.signature(ips, path: "/tmp/x.ips"))
        XCTAssertEqual(sig["signature"].s, "EXC_BREAKPOINT SIGTRAP Fatal error: Index out of range at Demo`Model.load() < dyld`start")
        XCTAssertEqual(Proof.split("AC12: Sorts by date").0, "AC12")
        XCTAssertEqual(Proof.split("[ac3] Plays").1, "Plays")
    }

    func testTemplateProbeIsTheOneTheStudioInstalls() throws {
        let file = FrameworkBoundaryTests.root.appendingPathComponent("../../plugins/game-studio/templates/swift/App/StudioProbe.swift").path
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), Proof.probeSource)
    }

    /// Work 23's exact criteria (wf.verification.checks): identifiers and test-asking criteria must not demand an owner check.
    static let ac1 = "A unit test shows that launching with the alarm off removes a pending \"sample.alarm\" request"
    static let ac2 = "Launching with the alarm on still schedules only the AlarmKit alarm, with no legacy notification"
    static let ac5 = "Explain why the related earlier attempt(s) did not prove or resolve this symptom, and verify the original behavior end to end."

    func testWork23CriteriaNeedNoRuleOwnerCheck() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let req = Proof.requirements([:], [Self.ac1, Self.ac2, Self.ac5], .null)
        XCTAssertEqual(req[0]["needs"], J(["automated"]), "AC1 asks for a unit test; \"sample.alarm\" is an identifier")
        XCTAssertEqual(req[1]["needs"], J(["automated", "real-device"]), "AC2 is AlarmKit scheduling: device, not a person")
        XCTAssertEqual(req[2]["needs"], J(["automated"]), "discipline criterion")
        XCTAssertFalse(Verification.inferredMethods("removes the `sample.alarm` request and alarmEnabled flag").contains("owner"))
        XCTAssertTrue(Verification.inferredMethods("The alarm rings at the set time").contains("owner"))
    }

    func testQAOwnerMethodIsRejectedOnDisciplineCriteria() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let report: JSON = ["acceptance_checks": [["criterion": J("AC1: \(Self.ac5)"), "method": "owner", "passed": false, "evidence": ""]]]
        XCTAssertEqual(Proof.requirements([:], [Self.ac5], report)[0]["needs"], J(["automated"]))
    }

    func testConfidentLearnedAutomatedOnlyOverridesRuleHit() {
        let saved = Proof.learned
        defer { Proof.learned = saved }
        Proof.learned = { _ in (device: 0.05, owner: 0.02, basis: "test") }
        let r = Proof.requirements([:], ["The alarm rings at the set time"], .null)[0]
        XCTAssertEqual(r["needs"], J(["automated"]))
        XCTAssertTrue(r["why"]["automated"].s.hasPrefix("learned"), r["why"].dump())
        Proof.learned = { _ in (device: 0.5, owner: 0.5, basis: "test") }
        XCTAssertEqual(Proof.requirements([:], ["The alarm rings at the set time"], .null)[0]["needs"], J(["automated", "real-device", "owner"]), "unsure model keeps the rule")
    }

    /// Pilot app #28: four criteria began with "A unit test shows", the tests passed, and the owner was asked to check two of them on a phone,
    /// because the words "recorded" and "alarm" look like it. QA has read the test, so it can still say that the test cannot show it.
    func testACriterionThatNamesItsTestIsNotSentToAPhoneByItsWords() throws {
        let saved = Proof.learned
        defer { Proof.learned = saved }
        Proof.learned = { _ in (device: 0.95, owner: 0.9, basis: "test") }
        let w: JSON = ["id": 1, "kind": "feature", "title": "Notes", "payload": [:]]
        let named = ["A unit test shows that a recorded note is linked to the second alarm.", "A UI check in the iOS Simulator shows both alarms in the list."]
        let needs = Proof.requirements(w, named + ["The recorded note is heard."], .null).map { $0["needs"].strings }
        XCTAssertEqual(needs, [["automated"], ["automated"], ["automated", "real-device", "owner"]])
        let asked: JSON = ["id": 1, "kind": "feature", "title": "Notes", "payload": ["acceptance": J(named)]]
        XCTAssertEqual(Proof.requirements(asked, named, .null).map { $0["id"].s }, ["AC1", "AC2"], "the same words asked for a phone as the reported behaviour, AC0")
        XCTAssertEqual(Verification.inferredMethods(asked, named), [])
        let there = "An integration test verifies on a physical iPhone that the recording survives a restart."
        XCTAssertEqual(Proof.requirements(w, [there], .null)[0]["needs"].strings, ["automated", "real-device", "owner"], "this test needs the phone")
        let qa: JSON = ["acceptance_checks": [["criterion": J(named[0]), "method": "real-device", "passed": false, "evidence": "the test uses a fake recorder"]]]
        XCTAssertEqual(Proof.requirements(w, named, qa)[0]["needs"].strings, ["automated", "real-device"])
    }

    /// A plan numbered the owner's criteria, and the pilot app's item #26 had each of them twice: nine more checks for every review. The
    /// number also hid "A unit test shows" from the rule that a test is enough, so a real iPhone was asked for.
    func testAPlansNumberedCriteriaAreTheOwnersCriteria() {
        let asked = ["A unit test shows that the alarm sound is kept.", "The list shows  every alarm."]
        let w: JSON = ["id": 1, "kind": "feature", "title": "Many alarms", "payload": ["acceptance": J(asked)]]
        let s: JSON = ["plan": ["acceptance": ["AC1: A unit test shows that the alarm sound is kept.", "[AC2] the list shows every alarm.", "AC3: Volume is remembered."]]]
        let all = Workflow.acceptance(s, w)
        XCTAssertEqual(all, ["A unit test shows that the alarm sound is kept.", "the list shows every alarm.", "Volume is remembered."])
        XCTAssertEqual(Proof.requirements(w, all, [:]).first { $0["id"].s == "AC1" }?["needs"].strings, ["automated"])
        XCTAssertEqual(Workflow.acceptance([:], ["id": 1, "kind": "feature", "payload": ["acceptance": ["AC7: Only this."]]]), ["Only this."])
    }
}
