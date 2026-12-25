// The Usage page's own numbers: how a window filled up, what ran meanwhile, when it is full, and where the tokens went.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class BurnTests: Base {
    private let hour = 3600.0
    private func read(_ at: Double, _ used: Double, _ resets: Double) -> JSON { ["ts": .double(at), "used_pct": .double(used), "resets_at": .double(resets)] }
    private func run(_ from: Double, _ to: Double, _ work: Int = 1, _ app: String = "demo") -> JSON {
        ["started": .double(from), "ended": .double(to), "work_id": J(work), "project": J(app), "name": "build:apple_engineering", "title": "A title"]
    }
    private func week(_ readings: [JSON], runs: [JSON] = [], kept: Double = 10, at: Double) -> JSON {
        Burn.window("seven_day", used: readings.last?["used_pct"].dbl ?? 0, resets: 7 * 24 * hour, kept: kept, readings: readings, runs: runs, at: at)
    }

    /// The curve has only the points where it bends, begins with its window, and takes nothing from the window before.
    func testTheCurveIsThatOfThisWindow() {
        let end = 7 * 24 * hour
        let w = week([read(-2 * hour, 80, 0), read(hour, 0, end), read(2 * hour, 5, end + 40), read(3 * hour, 5, end), read(4 * hour, 5, end), read(5 * hour, 9, end)], at: 6 * hour)
        XCTAssertEqual(w["from"].dbl, 0); XCTAssertEqual(w["to"].dbl, end)
        XCTAssertEqual(w["points"].arr.map { $0[1].dbl }, [0, 5, 5, 9, 9])
        XCTAssertEqual(w["points"].arr.map { $0[0].dbl / hour }, [1, 2, 4, 5, 6])
    }

    /// Points that a window gained while an agent of the studio ran, and the others. A reading that falls and comes back gains nothing.
    func testWhatRoseWhileTheStudioWorked() {
        let end = 7 * 24 * hour
        let w = week([read(hour, 10, end), read(2 * hour, 20, end), read(3 * hour, 18, end), read(4 * hour, 20, end), read(6 * hour, 28, end)],
                     runs: [run(hour, 2 * hour), run(1.5 * hour, 2 * hour, 2), run(5 * hour, 6 * hour)], at: 6 * hour)
        XCTAssertEqual(w["share"]["before"].dbl, 10, "it was at 10% at the first reading: nobody knows from what")
        XCTAssertEqual(w["share"]["studio"].dbl, 14, "10 in the first hour, and half of the 8 that came in two hours of which an agent ran one")
        XCTAssertEqual(w["share"]["rest"].dbl, 4)
    }

    /// A provider can set the count back in the middle of a window. What was used before that is not part of what is used now.
    func testACountThatWasSetBackBeginsAgain() {
        let end = 7 * 24 * hour
        let w = week([read(0, 0, end), read(hour, 33, end), read(2 * hour, 1, end), read(3 * hour, 21, end)], runs: [run(0, hour), run(2 * hour, 2.5 * hour)], at: 3 * hour)
        XCTAssertEqual(w["share"]["studio"].dbl, 10); XCTAssertEqual(w["share"]["rest"].dbl, 10); XCTAssertEqual(w["share"]["before"].dbl, 1)
        XCTAssertEqual(w["share"]["since"].dbl, 2 * hour)
        XCTAssertTrue(week([read(0, 0, end), read(hour, 20, end), read(2 * hour, 18, end)], at: 3 * hour)["share"]["since"].isNull, "a correction by two points is none")
    }

    func testThePaceSaysWhenTheKeptPartBegins() {
        let end = 7 * 24 * hour
        let w = week([read(0, 0, end), read(24 * hour, 20, end), read(48 * hour, 44, end)], at: 48 * hour)
        XCTAssertEqual(w["pace"]["per_hour"].dbl, 1, accuracy: 0.001)
        XCTAssertEqual(w["pace"]["over_h"].dbl, 24)
        XCTAssertEqual(w["pace"]["full_at"].dbl / hour, 94, accuracy: 0.01)                 // 46 points to 90%
        XCTAssertEqual(w["pace"]["end"].dbl, 100)
        let back = week([read(0, 0, end), read(24 * hour, 60, end), read(36 * hour, 0, end), read(48 * hour, 12, end)], at: 48 * hour)
        XCTAssertEqual(back["pace"]["per_hour"].dbl, 1, accuracy: 0.001, "only what came after it was set back"); XCTAssertEqual(back["pace"]["over_h"].dbl, 12)
        let calm = week([read(0, 0, end), read(24 * hour, 20, end), read(48 * hour, 20, end)], at: 48 * hour)
        XCTAssertTrue(calm["pace"]["full_at"].isNull); XCTAssertEqual(calm["pace"]["end"].dbl, 20)
        XCTAssertTrue(week([read(0, 0, end), read(48 * hour, 95, end)], at: 48 * hour)["pace"]["full_at"].isNull, "it is there already")
        XCTAssertTrue(week([read(47 * hour, 40, end)], at: 48 * hour)["pace"].isNull, "one reading has no pace")
        XCTAssertTrue(week([read(0, 0, end), read(hour, 3, end)], at: hour)["pace"].isNull, "an hour says nothing about a week")
    }

    /// Runs of one item that follow each other are one mark, and one that still goes on ends now.
    func testRunsOfOneItemAreOneMark() {
        let end = 7 * 24 * hour
        var open = run(5 * hour, 0, 2); open["ended"] = .null
        let w = week([read(hour, 1, end)], runs: [run(-hour, hour), run(hour + 60, 2 * hour), run(4 * hour, 4.5 * hour), open], at: 6 * hour)
        XCTAssertEqual(w["runs"].arr.map { $0["from"].dbl / hour }, [0, 4, 5])
        XCTAssertEqual(w["runs"].arr.map { $0["to"].dbl / hour }, [2, 4.5, 6])
        XCTAssertEqual(w["runs"].arr.map { $0["n"].int }, [2, 1, 1])
    }

    /// A plan opens when its last full window does, and the studio goes on with the plan that opens first.
    func testWhenWorkGoesOn() throws {
        let t = now()
        try Quota.record("claude_sub", "five_hour", 95, t + hour, "provider-reported", "test")
        try Quota.record("claude_sub", "seven_day", 96, t + 50 * hour, "provider-reported", "test")
        try Quota.record("codex_sub", "43200m", 99, t + 500 * hour, "provider-reported", "test")
        var r = try Burn.report()
        XCTAssertFalse(r["next"]["now"].truthy)
        XCTAssertEqual(r["next"]["provider"].s, "claude")
        XCTAssertEqual(r["next"]["at"].dbl, t + 50 * hour, accuracy: 1, "the five hours are over sooner, but the week is full too")
        XCTAssertEqual(r["plans"].arr.map { $0["provider"].s }, ["claude", "codex"])
        XCTAssertEqual(r["plans"][0]["windows"].arr.map { $0["win"].s }, ["five_hour", "seven_day"])
        XCTAssertEqual(r["plans"][0]["tight"].s, "claude_sub:seven_day")
        XCTAssertEqual(r["unread"].strings, ["claude_api", "chatgpt_chat", "openai_api"])
        try Quota.record("claude_sub", "seven_day", 10, t + 50 * hour, "provider-reported", "test")
        try Quota.record("claude_sub", "five_hour", 40, t + hour, "provider-reported", "test")
        r = try Burn.report()
        XCTAssertTrue(r["next"]["now"].truthy); XCTAssertEqual(r["next"]["room"].dbl, 40); XCTAssertEqual(r["plans"][0]["tight"].s, "claude_sub:five_hour")
    }

    /// Another agent than those two can work while both are full. The page said that nothing could start.
    func testAnotherProviderWithRoomCounts() throws {
        for pool in ["claude_sub", "codex_sub"] { try Quota.record(pool, "seven_day", 99, now() + 50 * hour, "provider-reported", "test") }
        try Config.set("providers.gemini.enabled", false)
        XCTAssertFalse(try Burn.report()["next"]["now"].truthy)
        try Config.set("providers.gemini.enabled", true)
        let next = try Burn.report()["next"]
        XCTAssertTrue(next["now"].truthy); XCTAssertEqual(next["provider"].s, "gemini"); XCTAssertEqual(next["name"].s, Connections.title("gemini").name)
    }

    /// The chat of ChatGPT has a limit that does not stop Codex: a number typed in for it decided when Codex goes on.
    func testOnlyTheWindowsOfItsOwnPoolDecide() throws {
        let t = now()
        try Quota.record("codex_sub", "five_hour", 99, t + hour, "provider-reported", "test")
        try Quota.setManual("chatgpt_chat", "five_hour", 100, resetsAt: t + 90 * hour)
        let codex = try Burn.report()["plans"][1]
        XCTAssertEqual(codex["tight"].s, "codex_sub:five_hour"); XCTAssertEqual(codex["until"].dbl, t + hour, accuracy: 1)
        XCTAssertEqual(codex["windows"].arr.map { $0["id"].s }.sorted(), ["chatgpt_chat:five_hour", "codex_sub:five_hour"])
    }

    /// A plan that refuses for a while is not a plan that is used up, and one without a fresh reading has no measured room.
    func testWhyItWaitsAndWhatIsNotKnown() throws {
        let t = now()
        try Quota.record("claude_sub", "seven_day", 40, t + 50 * hour, "provider-reported", "test")
        try Quota.record("codex_sub", "seven_day", 99, t + 90 * hour, "provider-reported", "test")
        try Quota.markThrottled("claude", t + 900, "test")
        var next = try Burn.report()["next"]
        XCTAssertEqual(next["provider"].s, "claude"); XCTAssertFalse(next["full"].truthy); XCTAssertEqual(next["reason"].s, "throttled"); XCTAssertEqual(next["at"].dbl, t + 900, accuracy: 1)
        try DB.kvSet("throttle", [:])
        try DB.x("UPDATE quota SET ts=ts-40000 WHERE pool='claude_sub'")
        let r = try Burn.report(); next = r["next"]
        XCTAssertTrue(next["now"].truthy); XCTAssertTrue(next["unread"].truthy, "the last reading is too old"); XCTAssertTrue(r["plans"][0]["unread"].truthy)
        try Quota.record("claude_sub", "seven_day", 96, t + 50 * hour, "provider-reported", "test")
        XCTAssertTrue(try Burn.report()["next"]["full"].truthy)
    }

    func testWithoutAReadingNothingIsClaimed() throws {
        let r = try Burn.report()
        XCTAssertTrue(r["plans"].arr.allSatisfy { $0["windows"].arr.isEmpty })
        XCTAssertTrue(r["next"]["unread"].truthy)
    }

    /// Fresh tokens by day, app and item; what an agent did for no item is there too.
    func testWhereTheTokensWent() throws {
        _ = try project("one"); _ = try project("two")
        try DB.x("INSERT INTO work(id,project,title,state) VALUES(101,'one','First','done'),(102,'one','Second','blocked'),(103,'two','Third','done')")
        let noon = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 - 12 * hour       // yesterday, whatever the time is now
        func span(_ work: Int?, _ app: String?, _ step: String, _ at: Double, _ fresh: Int, ok: Bool = true) throws {
            try DB.x("INSERT INTO spans(work_id,project,kind,name,provider,started,ended,dur_s,ok,input,cached,output,cost_usd) VALUES(?,?,'agent',?,'claude',?,?,60,?,?,1000,0,0.5)",
                     work, app, step + ":x", at, at + 60, ok ? 1 : 0, fresh)
        }
        try span(101, "one", "build", noon, 100); try span(101, "one", "qa", noon + 60, 50, ok: false); try span(102, "one", "build", noon - 86400, 300)
        try span(103, "two", "build", noon, 200); try span(nil, nil, "agent", noon, 7); try span(103, "two", "build", noon - 40 * 86400, 9000)
        let s = try Burn.spent(days: 7)
        XCTAssertEqual(s["days"].arr.count, 7)
        XCTAssertEqual(s["days"][5]["apps"].obj.mapValues { $0.int }, ["one": 150, "two": 200, "": 7])
        XCTAssertEqual(s["days"][4]["apps"].obj.mapValues { $0.int }, ["one": 300])
        XCTAssertEqual(s["apps"].arr.map { $0["app"].s }, ["one", "two", ""])
        XCTAssertEqual(s["apps"][0]["tokens"].int, 450); XCTAssertEqual(s["tokens"].int, 657); XCTAssertEqual(s["runs"].int, 5)
        XCTAssertEqual(s["apps"][0]["items"].arr.map { $0["title"].s }, ["Second", "First"])
        XCTAssertEqual(s["apps"][0]["items"][1]["steps"].arr.map { "\($0["step"].s) \($0["tokens"].int)" }, ["build 100", "qa 50"])
        XCTAssertEqual(s["apps"][0]["items"][1]["failed"].int, 1)
        let day = try Burn.spent(days: 7, day: s["days"][5]["at"].dbl)
        XCTAssertEqual(day["tokens"].int, 357, "the list is that of the day"); XCTAssertEqual(day["days"].arr.count, 7, "the days stay")
    }

    /// A window of thirty days was cut to its last seven: the beginning of the curve was gone.
    func testReadingsStayAsLongAsTheirWindow() throws {
        for win in ["43200m", "seven_day"] {
            try DB.x("INSERT INTO quota(ts,pool,win,used_pct,resets_at,label,source) VALUES(?,'codex_sub',?,5,?,'provider-reported','t')", now() - 20 * 86400, win, now() + 86400)
            try Quota.record("codex_sub", win, 6, now() + 86400, "provider-reported", "t")
        }
        XCTAssertEqual(try DB.q("SELECT win FROM quota WHERE used_pct=5").map { $0["win"].s }, ["43200m"])
    }

    func testTheReserveIsSetWhereItIsShown() throws {
        try DB.x("INSERT INTO work(project,title,state,not_before) VALUES('demo','t','waiting_quota',?)", now() + 9000)
        XCTAssertEqual(try Quota.setReserve("43200m", 4), 1, "waiting work looks again")
        XCTAssertEqual(Config.get("reserve.seven_day").dbl, 4); XCTAssertEqual(Quota.reserve("43200m"), 4); XCTAssertEqual(Quota.reserve("five_hour"), 20)
        XCTAssertThrowsError(try Quota.setReserve("seven_day", 51)); XCTAssertThrowsError(try Quota.setReserve("month", 5))
    }
}
