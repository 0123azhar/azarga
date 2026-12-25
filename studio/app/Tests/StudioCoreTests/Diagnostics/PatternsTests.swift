// What keeps going wrong: failures in patterns with a cause, whether they still happen, what was decided about them, and the brief for an agent.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class PatternsTests: WorkflowBase {
    let day = 86400.0

    /// One ended span; `ago` in days.
    @discardableResult
    func span(_ kind: String, _ name: String, _ error: String = "", ago: Double = 0.1, work: Int = 1, parent: Int? = nil, provider: String = "claude", secs: Double = 2) -> Int {
        let at = now() - ago * day, id = Spans.open(kind, name, work: work, project: slug, parent: parent, provider: provider, started: at)
        Spans.close(id, ok: error.isEmpty, error: error, ended: at + secs)
        return id
    }
    func patterns(_ days: Int = 7) throws -> [Patterns.Pattern] { try Patterns.find(days: days) }
    func only(_ id: String) throws -> Patterns.Pattern {
        let all = try patterns()
        return try XCTUnwrap(all.first { $0.id.hasPrefix(id) }, "\(id) not in \(all.map(\.id))")
    }

    func testEachFailureHasTheCauseThatSaysWhoActs() throws {
        let cases: [(String, String, String, Patterns.Cause)] = [
            ("tool", "term_run", "<tool_use_error>Error: No such tool available: term_run</tool_use_error>", .studio),
            ("tool", "mcp__studio__apple_build", "tool call error: tool call failed for `studio/apple_build`\n\nCaused by:\n    timed out awaiting tools/call after 300s", .studio),
            ("tool", "mcp__studio__file_edit", "failed", .studio),
            ("tool", "StructuredOutput", "Output does not match required schema: root: must have required property 'verdict'", .model),
            ("tool", "mcp__studio__ui_tap", "FAIL: ui_tap: no element labelled 'Mon'", .model),
            ("tool", "mcp__studio__apple_test", "FAIL: test ios-sim: fail - 3 passed, 1 failed", .app),
            ("tool", "mcp__studio__apple_build", "FAIL: build ios-build: fail - built, but the app's Info.plist is wrong (1 problem)", .app),
            ("tool", "mcp__studio__apple_install_launch", "FAIL: install+launch on iPhone: fail install or launch failed", .setup),
            ("tool", "mcp__studio__xcode_GetTestList", "FAIL: xcode_GetTestList: Xcode needs you to approve the studio once", .setup),
            ("agent", "build:apple_engineering", "The 'gpt-9' model is not supported when using Codex with a ChatGPT account.", .provider),
            ("retry", "claude", "API Error: 529 overloaded_error", .provider),
            ("work", "Many alarms", "verification needed: AC9 (owner check)", .owner),
            ("step", "qa", "token budget used up before qa: 1810750 of 1500000 fresh tokens", .limit),
            ("step", "build", "xcodebuild exited 65", .unknown),
            // a line number is no HTTP status, and a red build no provider
            ("tool", "mcp__studio__apple_build", "FAIL: build: View.swift:401:12: error: cannot find 'x' in scope", .app),
            ("tool", "mcp__studio__apple_test", "FAIL: test: 429 passed, 1 failed", .app),
            ("step", "verify", "tests failed: LoginTests.swift:503: rate limit is shown", .app),
            ("agent", "build:x", "API Error: 401 invalid credentials", .provider),
        ]
        for (kind, name, error, cause) in cases { XCTAssertEqual(Patterns.cause(kind, name, error), cause, "\(kind) \(name): \(error)") }
    }

    func testRepeatsOfOneFailureAreOnePatternWithItsTrendAndWhatItCost() throws {
        for i in 0..<3 {
            let agent = span("agent", "build:apple_engineering", ago: Double(i) + 0.2)
            span("tool", "term_run", "Error: No such tool available: term_run", ago: Double(i) + 0.2, work: i + 1, parent: agent, secs: 1)
            if i < 2 { span("tool", "mcp__studio__term_run", ago: Double(i) + 0.2, work: i + 1, parent: agent) }
        }
        span("tool", "image_view", "Error: No such tool available: image_view", ago: 9)              // the seven days before
        let p = try only("no-such-tool")
        XCTAssertEqual([p.count, p.before, p.recovered, p.calls], [3, 1, 2, 5])
        XCTAssertEqual(p.works, [1, 2, 3]); XCTAssertEqual(p.names, ["term_run"])
        XCTAssertEqual(p.days.count, 7); XCTAssertEqual(p.days.reduce(0, +), 3); XCTAssertEqual(p.days.first, 0)
        XCTAssertEqual(p.lost, 3, accuracy: 0.1)
        XCTAssertFalse(p.means.isEmpty || p.todo.isEmpty)
        XCTAssertTrue(p.attention)
    }

    /// A failed call fails its agent, that the step, and that the item: it is one failure, not four.
    func testAFailureIsCountedWhereItHappened() throws {
        let work = Spans.open("work", "Item", work: 1, project: slug), step = Spans.open("step", "build", work: 1, project: slug, parent: work)
        span("agent", "build:x", "boom at 12", parent: step)
        Spans.close(step, ok: false, error: "agent task 'build' failed twice: boom at 12"); Spans.close(work, ok: false, error: "agent task 'build' failed twice")
        let all = try patterns()
        XCTAssertEqual(all.map(\.count), [1]); XCTAssertEqual(all.first?.names, ["build:x"])
    }

    /// Three calls with a model that the plan does not have, in one item and one minute, were shown as a failure that keeps happening.
    func testOneIncidentIsNoPattern() throws {
        for i in 0..<5 { span("agent", "build:x", "The 'gpt-9' model is not supported", ago: 1 + Double(i) / 86400) }
        XCTAssertFalse(try only("model-refused").attention)
        span("agent", "build:x", "The 'gpt-9' model is not supported", ago: 3)
        XCTAssertTrue(try only("model-refused").attention, "the same on another day")
    }

    func testRedTestsAndWaitsForTheOwnerNeedNoFix() throws {
        for _ in 0..<9 { span("tool", "mcp__studio__apple_test", "FAIL: test macos: fail - 1 failed"); span("work", "Item", "verification needed: AC1 (owner confirms)") }
        let all = try patterns()
        XCTAssertEqual(Set(all.map(\.cause)), [.app, .owner])
        XCTAssertFalse(all.contains(where: \.attention))
        XCTAssertFalse(try Diag.triage().contains { $0.level < 2 && ($0.title.contains("apple_test") || $0.title.contains("Item")) })
    }

    // MARK: does it still happen?

    func testAFixIsProvenByCallsNotByTime() throws {
        for i in 0..<4 { span("tool", "term_run", "No such tool available: term_run", ago: 3); if i > 1 { span("tool", "mcp__studio__term_run", ago: 3) } }      // 4 of 6 calls
        try DB.kvSet(Updates.key, ["list": [["version": "1.0", "at": .double(now() - 5 * day)], ["version": "1.1", "at": .double(now() - 2 * day)]]])
        var p = try only("no-such-tool")
        XCTAssertEqual(p.state, .untested); XCTAssertEqual(p.since, "1.1"); XCTAssertEqual(p.needed, 3)      // (1 - 4/6)^3 < 5%
        span("tool", "mcp__studio__term_run", ago: 1)
        XCTAssertEqual(try only("no-such-tool").state, .untested, "one good call says little")
        span("tool", "mcp__studio__term_run", ago: 1); span("tool", "mcp__studio__term_run", ago: 1)
        p = try only("no-such-tool")
        XCTAssertEqual(p.state, .gone); XCTAssertEqual(p.chances, 3); XCTAssertFalse(p.attention)
        span("tool", "term_run", "No such tool available: term_run", ago: 0.5)
        XCTAssertEqual(try only("no-such-tool").state, .active)
    }

    func testHandledPatternsStayQuietUntilTheyComeBack() throws {
        for i in 1...3 { span("tool", "term_run", "No such tool available: term_run", ago: 1, work: i) }
        let id = try only("no-such-tool").id
        XCTAssertThrowsError(try Patterns.mark(id, as: "fixed", note: " "), "a decision says why")
        XCTAssertThrowsError(try Patterns.mark("nope", as: "fixed", note: "x"))
        XCTAssertThrowsError(try Patterns.mark(id, as: "gone", note: "x"))
        try Patterns.mark(id, as: "fixed", note: "Prompt names the full tool", by: "cli")
        var p = try only("no-such-tool")
        XCTAssertEqual(p.state, .untested); XCTAssertFalse(p.attention, "handled: it waits for proof"); XCTAssertEqual(p.history.first?["note"].s, "Prompt names the full tool")
        span("tool", "term_run", "No such tool available: term_run", ago: -0.001)
        p = try only("no-such-tool")
        XCTAssertEqual(p.state, .returned); XCTAssertTrue(p.attention)
        try Patterns.mark(id, as: "expected", note: "Costs one turn")
        p = try only("no-such-tool")
        XCTAssertEqual(p.state, .expected); XCTAssertFalse(p.attention)
        XCTAssertEqual(p.history.map { $0["state"].s }, ["fixed", "expected"], "what was tried is never forgotten")
        try Patterns.mark(id, as: "open", note: "")
        XCTAssertEqual(try only("no-such-tool").state, .active)
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM audit WHERE event='diagnostics.marked'")?["n"].int, 3)
    }

    func testTheRunningVersionIsRecordedOnce() throws {
        try Updates.note("2.0", at: 100); try Updates.note("2.0", at: 200); try Updates.note("2.1", at: 300)
        XCTAssertEqual(try DB.kvGet(Updates.key)["list"].arr.map { $0["version"].s }, ["2.0", "2.1"])
        XCTAssertEqual(Updates.latest()?.version, "2.1"); XCTAssertEqual(Updates.latest()?.at, 300)
        try Updates.note("", at: 400)
        XCTAssertEqual(Updates.latest()?.version, "2.1")
    }

    // MARK: hand it over

    func testTheBriefSaysWhatHappensWhereToLookAndWhenItIsDone() throws {
        let agent = span("agent", "debug:apple_engineering", ago: 1)
        span("tool", "mcp__studio__file_read", ago: 1, parent: agent)
        for _ in 0..<3 { span("tool", "term_run", "No such tool available: term_run with key sk-abcdefghijklmnopqrstuv", ago: 1, parent: agent) }
        let id = try only("no-such-tool").id
        try Patterns.mark(id, as: "fixed", note: "Renamed the tool")
        let brief = try Patterns.brief(id)
        for s in ["No such tool available: term_run", "mcp__studio__file_read → term_run", "Sources/StudioCore/", "Renamed the tool", "studio red", "studio diag handled \(id)", "3 of 3 calls"] {
            XCTAssertTrue(brief.contains(s), "\(s) missing from\n\(brief)")
        }
        XCTAssertFalse(brief.contains("sk-abc"), brief)
        XCTAssertThrowsError(try Patterns.brief("nope"))
    }

    /// Spans that "Close them" ended are the traces of a crash that was dealt with, not new failures.
    func testRecordsClosedByARepairAreNoFailures() throws {
        for i in 1...3 { _ = Spans.open("step", "build", work: i, project: slug, started: now() - Double(i) * day) }
        XCTAssertTrue(try Diag.fix("spans")["ok"].truthy)
        XCTAssertEqual(try patterns().map(\.id), [])
    }

    /// The first overload was a retry span, and retries exist for failures only: the agents' good runs have to count.
    func testAFailureOfSeveralKindsIsProvenByAllItsCalls() throws {
        span("retry", "claude", "API Error: 529 overloaded_error", ago: 3); span("agent", "build:x", "API Error: 529 overloaded_error", ago: 2)
        for i in 0..<8 { span("agent", "build:x", ago: 2 + Double(i) / 10) }
        try Patterns.mark("provider-limit", as: "fixed", note: "second provider")
        try DB.kvChange(Patterns.key) { $0["provider-limit"]["at"] = .double(now() - day) }
        for i in 0..<40 { span("agent", "build:x", ago: 0.5 + Double(i) / 1000) }
        let p = try only("provider-limit")
        XCTAssertEqual(p.chances, 40); XCTAssertEqual(p.state, .gone, p.proof)
    }

    func testUnreadableRecordsAreNoGoodNews() throws {
        try DB.x("ALTER TABLE spans RENAME TO gone")
        defer { _ = try? DB.x("ALTER TABLE gone RENAME TO spans") }
        XCTAssertThrowsError(try patterns())
    }

    /// Codex names a shell call after its command, which may hold a key; and an app may be called like the studio.
    func testABriefKeepsItsCommandsAndNoSecret() throws {
        try DB.x("UPDATE projects SET name='Studio', slug=slug WHERE slug=?", slug)
        let agent = span("agent", "build:x")
        for i in 1...3 {
            span("tool", "shell: curl -H 'Authorization: Bearer sk-ant-abcdefghijklmnopqrstuvwxyz'", work: i, parent: agent)
            span("tool", "term_run", "Error: No such tool available: term_run", work: i, parent: agent)
        }
        try Patterns.mark("no-such-tool", as: "fixed", note: "Studio names them in full")
        let brief = try Patterns.brief("no-such-tool")
        XCTAssertFalse(brief.contains("sk-ant") || brief.contains("curl"), brief)
        for part in ["`studio diag handled no-such-tool", "`studio red ", "Sources/StudioCore/Work/Experts.swift", "pilot app names them in full"] { XCTAssertTrue(brief.contains(part), "\(part) not in\n\(brief)") }
    }

    /// A brief is pasted elsewhere, and this repository is public.
    func testTheBriefNamesNoAppDeviceOrPerson() throws {
        let dir = p["workdir"].s
        for i in 1...3 { span("tool", "mcp__studio__apple_install_launch", "FAIL: install+launch on Kim Example's iPad: Pocket Pomodoro in \(dir)/App/A.swift, log ~, \(NSHomeDirectory())/x.log", work: i) }
        let brief = try Patterns.brief("device")
        for s in ["Kim", "Pocket", slug, dir, NSHomeDirectory(), NSUserName()] { XCTAssertFalse(brief.contains(s), "\(s) in\n\(brief)") }
        XCTAssertTrue(brief.contains("the owner's iPad: pilot app in APP/App/A.swift"), brief)
    }

    func testAgentsReadAndMarkPatternsToo() throws {
        for i in 1...3 { span("tool", "term_run", "No such tool available: term_run", ago: 1, work: i) }
        let id = try only("no-such-tool").id, mcp = OwnerMCP()
        let list = mcp.call("studio_diagnostics", ["action": "patterns"])
        XCTAssertTrue(list.hasPrefix("OK: 1 to fix") && list.contains(id), list)
        XCTAssertTrue(mcp.call("studio_diagnostics", ["action": "brief", "pattern": J(id)]).contains("Done when"))
        XCTAssertTrue(CLI.main(["diag", "patterns"]).out.contains(id))
        XCTAssertTrue(CLI.main(["diag", "brief", id]).out.contains("Done when"))
        XCTAssertTrue(CLI.main(["diag", "handled", id, "full", "names"]).out.hasPrefix("OK"))
        XCTAssertEqual(try only("no-such-tool").history.first?["note"].s, "full names")
        XCTAssertTrue(OwnerMCP(actor: "remote").call("studio_diagnostics", ["action": "handled", "pattern": J(id), "query": "x"]).hasPrefix("FAIL"), "it reads only")
    }
}
