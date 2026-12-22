// SwilChain run capture in Studio: an opted-in work item dispatched through normal provider selection, the build-log fixture
// exported and reopened from a file, and the live route over the session in flight. Sim provider and MockLLM only: no credentials.
//   Regression test for a capture exported from Diagnostics (cd studio/app; SWILCHAIN_PATH=<checkout> tests another SwilChain):
//   SWILCHAIN_CAPTURE=<exported .json> swift test --filter CaptureDiagnosticsTests/testExportedBuildLogCapture
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class CaptureDiagnosticsTests: Base {
    var repo = "", w = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        repo = try gitRepo()
        w = try project(workdir: repo)
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 40)                                       // claude has more headroom: routed first
        addTeardownBlock { [previous = Providers.retrySleep] in Providers.retrySleep = previous }
        Providers.retrySleep = { _ in }
    }

    // MARK: an ordinary work item

    func testOptedInWorkItemExplainsTheBackendRetryAndMarksTheUnknownIssuer() throws {
        try Captures.setEnabled(w, true)
        try DB.kvSet("sim", ["claude": ["fail_times": 1, "fail_msg": "503 overloaded"], "codex": ["used_pct": 40]])
        let (_, r) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertEqual(r["provider"].s, "claude")                        // the transient failure was retried inside RetryingBackend

        // filed under this item and the step that ran
        let step = try XCTUnwrap(DB.one("SELECT id FROM steps WHERE work_id=? AND state='done'", w))["id"].int
        let metas = Captures.list(w)
        XCTAssertEqual(metas.map { [$0["step"].int, $0["work"].int] }, [[step, w]])
        XCTAssertEqual([metas[0]["provider"].s, metas[0]["node"].s], ["claude", "plan"])
        XCTAssertTrue(Captures.active().isEmpty)

        // reopened from disk, SwilChain's query explains the decision on this path
        let a = try Captures.load(metas[0]["path"].s)
        let second = try a.single(.backendStarted) { $0.attempt == 2 }
        let why = CaptureInspect.explain(a, second.id.rawValue)
        XCTAssertEqual(why["chain"].arr.map { $0["kind"].s }, ["backend.retry", "backend.attempt.ended", "backend.attempt.started"])
        XCTAssertEqual(why["causes"].arr.first { $0["relation"].s == "enabledBy" }?["kind"].s, "backend.retry")
        XCTAssertEqual(try a.single(.backendRetry).reason, .transient)
        XCTAssertEqual(a.totals.backendRetries, 1)
        XCTAssertEqual([a.totals.toolRetries, a.totals.toolExecutions], [0, 0])      // a whole-run repeat, not a tool execution

        // the provider tool: its end is paired by id (known); the response that issued it was never exposed (unknown)
        let tool = try a.single(.providerToolStarted)
        XCTAssertEqual(tool.link(.partOf)?.target, second.id)
        let toolWhy = CaptureInspect.explain(a, tool.id.rawValue)
        let issuer = try XCTUnwrap(toolWhy["causes"].arr.first { $0["relation"].s == "issuedBy" })
        XCTAssertEqual([issuer["known"], issuer["label"]], [false, "unknown"])
        XCTAssertTrue(toolWhy["end"].s.hasPrefix("unknown"), toolWhy["end"].s)
        let ended = try a.single(.providerToolEnded)
        XCTAssertEqual(CaptureInspect.explain(a, ended.id.rawValue)["causes"][0]["id"].int, tool.id.rawValue)
        XCTAssertEqual(a.findings.map(\.code), [.providerLinkUnknown])
        XCTAssertTrue(CaptureInspect.rows(a).contains { $0["id"].int == tool.id.rawValue && $0["unknown"].truthy })

        // safe by default: no prompt, path or session text in the export
        let text = String(decoding: try a.jsonData(), as: UTF8.self)
        XCTAssertFalse(text.contains(repo) || text.contains("do it"), text)

        // the waterfall's agent span names the captured step; the existing retry span and step cost stay as they were
        let agent = try XCTUnwrap(Diag.waterfall(w).first { $0["kind"].s == "agent" })
        XCTAssertEqual(agent["ref"].s, "step:\(step)")
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM spans WHERE kind='retry' AND work_id=?", w)?["n"].int, 1)
    }

    func testItemsWithoutCaptureRecordNothingAndKeepTheirTrace() throws {
        try DB.kvSet("sim", ["claude": ["used_pct": 10]])
        _ = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertTrue(Captures.list(w).isEmpty)
        XCTAssertFalse(Files.exists(Captures.dir()))
        XCTAssertEqual(try Diag.waterfall(w).map { $0["kind"].s }, ["agent", "tool"])
        try Captures.setEnabled(w, true)
        XCTAssertTrue(Captures.enabled(w))
        try Captures.setEnabled(w, false)
        XCTAssertFalse(Captures.enabled(w))
    }

    // MARK: the build-log fixture, exported and reopened

    func testBuildLogFixtureExportReopensAndPassesTheAssertions() throws {
        let run = try CaptureLab().run()
        let exported = Files.join(tmp, "exported-build-log.json")
        try Captures.export(run["path"].s, to: exported)
        try assertBuildLog(exported)
        XCTAssertEqual(Captures.fixtures().first?["executions"], ["CompileSwift": 2, "Ld": 1])   // the stub's own count agrees
        XCTAssertFalse(try String(contentsOfFile: exported).contains(BuildLogFixture.sentinel))
        let cmd = Captures.testCommand(exported)                         // what Diagnostics copies beside the fixture
        XCTAssertTrue(Files.exists(Files.join(cmd.dir, "Package.swift")) && cmd.dir.hasSuffix("studio/app"), cmd.dir)
        XCTAssertTrue(cmd.command.contains("SWILCHAIN_CAPTURE='\(exported)'") && cmd.command.contains("--filter CaptureDiagnosticsTests/testExportedBuildLogCapture"), cmd.command)
    }

    /// `finish` releases a run that may not have started yet: a gate it opened early would let A fail before B finished.
    func testReleaseEndsOnlyTheHold() {
        let f = BuildLogFixture(holdSecondAttempt: true)
        f.release()
        XCTAssertEqual([f.hold, f.aEntered, f.bEntered, f.bDone].map(\.opened), [true, false, false, false])
    }

    func testCopiedCommandRunsWithAndWithoutASiblingSwilChain() throws {
        try XCTSkipIf(env("SWILCHAIN_PATH") != nil, "SWILCHAIN_PATH decides the checkout for this run")
        let source = Files.join(tmp, "azarga/studio/app/Sources/StudioCore/Diagnostics/Captures.swift")
        XCTAssertEqual(Captures.testCommand("a.json", source: source).command,
                       "cd '\(tmp)/azarga/studio/app' && SWILCHAIN_CAPTURE='a.json' swift test --filter CaptureDiagnosticsTests/testExportedBuildLogCapture")
        try Files.write(Files.join(tmp, "swilchain/Package.swift"), "")
        XCTAssertTrue(Captures.testCommand("a.json", source: source).command.contains("&& SWILCHAIN_PATH='\(tmp)/swilchain' "))
        try Files.write(Files.join(tmp, "swilchain-public/Package.swift"), "")        // the pinned repository's name wins
        XCTAssertTrue(Captures.testCommand("a.json", source: source).command.contains("&& SWILCHAIN_PATH='\(tmp)/swilchain-public' SWILCHAIN_CAPTURE='a.json' "))
    }

    /// The regression test for a capture exported from the Diagnostics window: SWILCHAIN_CAPTURE=<file>.
    func testExportedBuildLogCapture() throws {
        guard let file = ProcessInfo.processInfo.environment["SWILCHAIN_CAPTURE"] else {
            throw XCTSkip("set SWILCHAIN_CAPTURE to a build-log capture exported from Diagnostics")
        }
        try assertBuildLog(file)
    }

    /// The Prompt 3 assertions on a saved build-log artifact, plus the causal path the inspector shows.
    func assertBuildLog(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let saved = try Captures.load(path)
        let expect = try CaptureExpectations(saved, scenario: "build-log")
        let a = try expect.toolRequest(step: 1, position: 0), b = try expect.toolRequest(step: 1, position: 1)
        try expect.executions(of: a, 2)
        try expect.retryBudget(of: a, maxAttempts: 2)
        try expect.result(of: a, .ok)
        try expect.executions(of: b, 1)
        try expect.result(of: b, .ok)
        try expect.noFinding(.toolFailed)

        let t = saved.totals
        XCTAssertEqual([t.modelResponses, t.toolRequests, t.toolExecutions, t.toolRetries, t.toolResults], [2, 2, 3, 1, 2], file: file, line: line)
        let m1 = try saved.single(.modelResponded) { $0.step == 1 }
        let second = try XCTUnwrap(saved.executions(of: a.id).dropFirst().first, file: file, line: line)

        // second attempt ← retry decision ← A's failed first attempt ← request A ← M1
        let why = saved.why(second.id)
        XCTAssertEqual(why.chain.map(\.kind), [.toolRetry, .toolEnded, .toolStarted, .toolRequested, .modelResponded, .modelRequested, .turnStarted], file: file, line: line)
        XCTAssertEqual([why.chain[3].event, why.chain[4].event], [a.id, m1.id], file: file, line: line)
        XCTAssertEqual(saved.event(why.chain[1].event)?.outcome, .retryable, file: file, line: line)
        let shown = CaptureInspect.explain(saved, second.id.rawValue)
        XCTAssertEqual(shown["chain"].arr.map { $0["id"].int }, why.chain.map(\.event.rawValue), file: file, line: line)

        // forward: A's successful result and the next model call that consumed it
        let result = try XCTUnwrap(saved.result(of: a.id), file: file, line: line)
        let next = try XCTUnwrap(saved.consumers(of: result.id).first, file: file, line: line)
        XCTAssertTrue(Set(saved.successors(of: second.id)).isSuperset(of: [result.id, next]), file: file, line: line)

        // B: same issuing response and consumer, one attempt, finished first, outside the retry's ancestry
        let bStart = try XCTUnwrap(saved.executions(of: b.id).first, file: file, line: line)
        let bResult = try XCTUnwrap(saved.result(of: b.id), file: file, line: line)
        XCTAssertEqual(saved.consumers(of: bResult.id).first, next, file: file, line: line)
        XCTAssertFalse(why.ancestry.contains(b.id) || why.ancestry.contains(bStart.id), file: file, line: line)
        let bEnd = try saved.single(.toolEnded) { $0.link(.endOf)?.target == bStart.id }
        let aFirstEnd = try saved.single(.toolEnded) { $0.link(.endOf)?.target == saved.executions(of: a.id)[0].id }
        XCTAssertLessThan(bEnd.id, aFirstEnd.id, file: file, line: line)
        XCTAssertEqual(CaptureInspect.explain(saved, bStart.id.rawValue)["cost"]["executions"].int, 1, file: file, line: line)

        // the same answer from a differently sorted timeline
        var shuffled = saved
        shuffled.events.reverse()
        XCTAssertEqual(shuffled.why(second.id), why, file: file, line: line)

        // cost: two responses with provider-reported usage
        let turn = try saved.single(.turnStarted)
        let cost = saved.cost(turn.id)
        XCTAssertEqual([cost.responses, cost.inputTokens, cost.outputTokens], [2, 240, 60], file: file, line: line)
    }

    // MARK: live inspection of the session the app shows

    func testLiveRouteAnswersWhileHeldAndMatchesTheExport() throws {
        let lab = CaptureLab()
        let live = try CaptureLive.start(port: 0, lab: lab)
        defer { live.listener.cancel() }
        let info = try XCTUnwrap(JSON.parse(Files.read(CaptureLive.infoPath())))
        XCTAssertEqual(info["port"].int, Int(live.port))
        func call(_ method: String, _ path: String, token: String? = nil) throws -> (Int, JSON) {
            let r = try Http.request("http://127.0.0.1:\(live.port)\(path)", method: method, headers: ["Authorization": "Bearer \(token ?? live.token)"])
            return (r.status, JSON.parse(String(decoding: r.data, as: UTF8.self)) ?? .null)
        }
        XCTAssertEqual(try call("GET", "/capture/state", token: "wrong").0, 401)

        XCTAssertEqual(try call("POST", "/capture/fixture/begin?hold=1").0, 200)
        var state: JSON = .null
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            state = try call("GET", "/capture/state").1
            if state["fixture"]["held"].truthy { break }
            usleep(20_000)
        }
        XCTAssertTrue(state["fixture"]["held"].truthy && state["fixture"]["active"].truthy, "\(state)")
        XCTAssertEqual(state["active"].arr.map { $0["key"].s }, ["fixture"])
        let selected = state["fixture"]["selected"], second = selected["a_second"].int
        XCTAssertGreaterThan(second, 0, "\(selected)")

        let (_, why) = try call("GET", "/capture/why?event=\(second)")
        XCTAssertEqual(why["chain"].arr.prefix(5).map { $0["kind"].s }, ["tool.retry", "tool.ended", "tool.started", "tool.requested", "model.responded"])
        XCTAssertEqual(why["chain"][3]["id"].int, selected["a"].int)
        XCTAssertEqual(why["chain"][4]["id"].int, selected["m1"].int)
        let (_, cost) = try call("GET", "/capture/cost?event=\(second)")
        XCTAssertEqual(cost["executions"].int, 1)
        XCTAssertNil(cost["elapsed_ms"].optDbl)                          // still in the tool body: no end recorded yet

        XCTAssertEqual(try call("POST", "/capture/release").0, 200)
        let (status, done) = try call("POST", "/capture/finish")
        XCTAssertEqual(status, 200, "\(done)")
        XCTAssertEqual(done["selected"]["a_second"].int, second)         // the live id is the exported id
        let saved = try Captures.load(done["path"].s)
        XCTAssertEqual(saved.why(CaptureEventID(rawValue: second)).chain.map(\.event.rawValue), why["chain"].arr.map { $0["id"].int })
        try assertBuildLog(done["path"].s)
        XCTAssertFalse(try call("GET", "/capture/state").1["fixture"]["active"].truthy)
    }
}
