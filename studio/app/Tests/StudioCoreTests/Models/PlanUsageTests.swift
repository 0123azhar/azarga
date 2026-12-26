// How much of a plan is used, as the agents' own command lines say it. No command line is started here.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class PlanUsageTests: Base {
    private var asked: [[String]] = []
    private var answer = "", cost = 0.0
    private let berlin = TimeZone(identifier: "Europe/Berlin")!
    private var bin: String { Files.join(tmp, "claude") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let rpc = Quota.rpc, find = Config.binOverride
        addTeardownBlock { Quota.rpc = rpc; Config.binOverride = find }
        for p in ["claude", "codex"] { try Config.set("providers.\(p).sim", false); try Files.write(Files.join(tmp, p), "x") }
        Config.binOverride = { [tmp] in Files.join(tmp, $0) }
        Accounts.cli = { [unowned self] _, args in
            asked.append(args)
            let said: JSON = args == PlanUsage.question ? ["result": J(answer), "total_cost_usd": .double(cost), "num_turns": 0] : ["loggedIn": true, "subscriptionType": "max"]
            return ShResult(code: 0, out: said.dump(), err: "")
        }
        Quota.rpc = { _, _ in [["account": ["planType": "plus"]], ["rateLimits": ["primary": ["windowDurationMins": 300, "usedPercent": 7, "resetsAt": .double(now() + 3600)]]]] }
    }

    /// As Claude Code writes a time: "Dec 26 at 3:10pm (Europe/Berlin)".
    private func words(_ t: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = berlin; f.dateFormat = "MMM d 'at' h:mma"; f.amSymbol = "am"; f.pmSymbol = "pm"
        return f.string(from: Date(timeIntervalSince1970: t)) + " (Europe/Berlin)"
    }

    private func usage(session: Int, week: Int, sessionEnds: Double, weekEnds: Double) -> String {
        """
        You are currently using your subscription to power your Claude Code usage

        Current session: \(session)% used · 1h 35m of 5h · resets \(words(sessionEnds))
        Current week (all models): \(week)% used · day 3 of 7 · resets \(words(weekEnds))
        Current week (Opus): 4% used · resets \(words(weekEnds))

        What's contributing to your usage?
          95%  Save max effort for hard tasks
        """
    }

    func testBothPlansAreReadFromTheirOwnCommandLines() throws {
        let ends = (now() / 60).rounded() * 60 + 7200
        answer = usage(session: 2, week: 31, sessionEnds: ends, weekEnds: ends + 3 * 86400)
        XCTAssertEqual(try Quota.refresh(force: true), ["claude": "read", "codex": "read"])
        let c = try Quota.latest("claude_sub")
        XCTAssertEqual(c.keys.sorted(), ["five_hour", "seven_day"], "the limit of one model is no window of its own")
        XCTAssertEqual(c["five_hour"]?["used_pct"].dbl, 2); XCTAssertEqual(c["seven_day"]?["used_pct"].dbl, 31)
        XCTAssertEqual(c["five_hour"]?["resets_at"].dbl, ends); XCTAssertEqual(c["seven_day"]?["resets_at"].dbl, ends + 3 * 86400)
        XCTAssertEqual(c["seven_day"]?["plan"].s, "max")
        XCTAssertEqual(JSON.parse(c["seven_day"]?["detail"].s ?? "")?["Opus"].dbl, 4)
        XCTAssertEqual(try Quota.latest("codex_sub")["five_hour"]?["used_pct"].dbl, 7)
        XCTAssertEqual(try Quota.providerState("claude")["label"].s, "provider-reported")
        XCTAssertEqual(Quota.said(["claude": "read", "codex": "read"]), "Claude read, Codex read")
        XCTAssertTrue(PlanUsage.how("claude").contains("answers /usage, without tokens. Last asked"), PlanUsage.how("claude"))
        _ = try Quota.refresh()
        XCTAssertEqual(asked.filter { $0 == PlanUsage.question }.count, 2)
        XCTAssertEqual(asked.filter { $0.first == "auth" }.count, 1, "the name of the plan is asked for once a day")
    }

    /// No conversation is kept, and no tool, settings file or server of the owner takes part.
    func testTheQuestionLeavesNothingBehind() {
        let q = PlanUsage.question
        XCTAssertEqual(Array(q.prefix(2)), ["-p", "/usage"])
        XCTAssertTrue(q.contains("--no-session-persistence") && q.contains("--strict-mcp-config"))
        for flag in ["--tools", "--setting-sources"] { XCTAssertEqual(q.firstIndex(of: flag).map { q[$0 + 1] }, "", flag) }
    }

    func testTheLinesThatNameALimit() throws {
        let t = 1_798_270_000.0                            // 26 December 2026, 08:26 in Berlin
        func read(_ line: String) -> PlanUsage.Window? { PlanUsage.windows(line, at: t).first }
        XCTAssertEqual(read("Current session: 20% used · 1h 35m of 5h · resets Dec 26 at 11:10am (Europe/Berlin)"), .init(win: "five_hour", name: "", used: 20, resets: 1_798_279_800))
        XCTAssertEqual(read("  Current week (all models): 16.55% used · resets Dec 30 at 2pm (Europe/Berlin)"), .init(win: "seven_day", name: "all models", used: 16.6, resets: 1_798_635_600))
        XCTAssertEqual(read("Current week: 3% used · resets 9am (Europe/Berlin)"), .init(win: "seven_day", name: "", used: 3, resets: 1_798_272_000))
        XCTAssertEqual(read("Current week (Opus): 3% used"), .init(win: "", name: "Opus", used: 3, resets: nil))
        XCTAssertEqual(read("Current session: 0% used"), .init(win: "five_hour", name: "", used: 0, resets: nil))
        XCTAssertEqual(read("Current session: 140% used · resets soon"), .init(win: "five_hour", name: "", used: 100, resets: nil))
        XCTAssertNil(read("Current session: resets Dec 26 at 11:10am")); XCTAssertNil(read("Last 24h · 378 requests")); XCTAssertNil(read("Estimated cost: $0.0000"))
        XCTAssertNil(read("Current session: 20% used · resets Dec 25 at 11:10am (Europe/Berlin)")?.resets, "a year from now cannot be the end of five hours")
        XCTAssertNil(read("Current session: 20% used · resets Foo 26 at 11:10am")?.resets); XCTAssertNil(read("Current session: 20% used · resets Dec 99 at 99:99pm")?.resets)
    }

    /// The old year ends, a clock is set back, and the minute that is named has just begun.
    func testTheTimeThatAnAnswerNames() throws {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Double { utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!.timeIntervalSince1970 }
        XCTAssertEqual(PlanUsage.time("Jan 2 at 14:30 (UTC)", after: at(2026, 12, 30, 9, 0)), at(2027, 1, 2, 14, 30))
        XCTAssertEqual(PlanUsage.time("12am (UTC)", after: at(2026, 12, 31, 23, 0)), at(2027, 1, 1, 0, 0)); XCTAssertEqual(PlanUsage.time("12:05pm (UTC)", after: at(2026, 12, 31, 3, 0)), at(2026, 12, 31, 12, 5))
        XCTAssertEqual(PlanUsage.time("3:10pm (UTC)", after: at(2026, 12, 26, 15, 10) + 20), at(2026, 12, 26, 15, 10))
        XCTAssertEqual(PlanUsage.time("Oct 25 at 2:30am (Europe/Berlin)", after: at(2026, 10, 24, 12, 0)), at(2026, 10, 25, 0, 30))
        XCTAssertNil(PlanUsage.time("soon", after: 0)); XCTAssertNil(PlanUsage.time("", after: 0))
    }

    /// Such a version takes the question for a prompt, which costs tokens each time.
    func testAVersionThatDoesNotKnowTheQuestionIsAskedOnce() throws {
        answer = "I can't look up your usage."; cost = 0.0004
        XCTAssertEqual(try Quota.refresh()["claude"].s, "failed")
        XCTAssertTrue(Quota.said(["claude": "failed", "codex": "read"]).hasPrefix("Claude not read (this version of Claude Code"), Quota.said(["claude": "failed", "codex": "read"]))
        _ = try Quota.refresh()
        XCTAssertEqual(asked.count, 1)
        _ = try Quota.refresh(force: true)
        XCTAssertEqual(asked.count, 2, "the owner may ask again")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5000)], ofItemAtPath: bin)          // it was updated
        answer = "Current session: 9% used"; cost = 0
        XCTAssertEqual(try Quota.refresh()["claude"].s, "read")
        XCTAssertEqual(try Quota.latest("claude_sub")["five_hour"]?["used_pct"].dbl, 9)
    }

    func testAnAnswerWithoutAPlanSaysWhatToDo() throws {
        answer = "Estimated cost:        $0.0000\nTotal duration (API):  0s"
        XCTAssertEqual(PlanUsage.read("claude").why, "Claude Code names no plan. Is it signed in to one?")
        answer = "Failed to load usage data"
        XCTAssertEqual(PlanUsage.read("claude").why, "Failed to load usage data")
        Accounts.cli = { _, _ in ShResult(code: 124, out: "", err: "") }
        XCTAssertEqual(PlanUsage.read("claude").why, "Claude Code gave no answer")
        Quota.rpc = { calls, _ in calls.map { _ in nil } }
        XCTAssertEqual(PlanUsage.read("codex").why, "Codex did not say how much of the plan is used. Is it signed in?")
        XCTAssertTrue(PlanUsage.how("claude").hasSuffix("but: Claude Code gave no answer"), PlanUsage.how("claude"))
        XCTAssertEqual(try Quota.latest("claude_sub").count + Quota.latest("codex_sub").count, 0)
    }

    /// Nobody is asked while the owner has switched it off, nor for an agent that has no plan.
    func testNobodyIsAskedWithoutAPlan() throws {
        var codex = 0
        Quota.rpc = { calls, _ in codex += 1; return calls.map { _ in nil } }
        func nobody(_ why: String, line: UInt = #line) throws {
            XCTAssertEqual(try Quota.refresh(force: true), ["claude": "off", "codex": "off"], line: line)
            for p in ["claude", "codex"] { XCTAssertEqual(PlanUsage.how(p), "not read: \(why)", line: line) }
        }
        try Components.set("plan_usage", on: false)
        try nobody("switched off on the Components page")
        XCTAssertNil(Quota.codexAfterRun())
        try Components.set("plan_usage", on: true)
        for p in ["claude", "codex"] { try Config.set("providers.\(p).account", ["mode": "key"]) }
        try nobody("an API key pays for it")
        XCTAssertNil(Quota.codexAfterRun())
        for p in ["claude", "codex"] { try Config.set("providers.\(p).account", ["mode": "plan"]) }
        Config.binOverride = { _ in "" }
        try nobody("it is not installed")
        for p in ["claude", "codex"] { try Config.set("providers.\(p).sim", true) }
        try nobody("it is simulated here")
        XCTAssertEqual(asked, []); XCTAssertEqual(codex, 0)
    }

    func testAPlanThatIsUsedUpStopsNewRuns() throws {
        let ends = (now() / 60).rounded() * 60 + 5400
        answer = usage(session: 100, week: 40, sessionEnds: ends, weekEnds: ends + 86400)
        Quota.rpc = { _, _ in [nil, ["ordinaryUsageAllowed": false, "rateLimits": ["primary": ["windowDurationMins": 300, "usedPercent": 100, "resetsAt": 4102444800]]]] }
        _ = try Quota.refresh()
        XCTAssertEqual(try Quota.throttledUntil("claude"), ends)
        XCTAssertEqual(try Quota.throttledUntil("codex"), 4102444800)
        XCTAssertEqual(Quota.codexAfterRun()?["throttled_until"].dbl, 4102444800)
    }

    /// Every run used to call the plan "pro", whichever it was.
    func testARunDoesNotRenameThePlan() throws {
        answer = "Current session: 9% used"
        _ = PlanUsage.read("claude")
        XCTAssertFalse(try Quota.ingestClaude(["status": "allowed", "rateLimitType": "five_hour", "utilization": 0.12, "resetsAt": .double(now() + 3600)]))
        XCTAssertEqual(try Quota.latest("claude_sub")["five_hour"]?["plan"].s, "max")
        XCTAssertEqual(try Quota.latest("claude_sub")["five_hour"]?["used_pct"].dbl, 12)
    }
}
