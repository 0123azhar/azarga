// Where the time of the work goes: each item's hours at work and waiting, what every stage costs and catches, and whether it gets better.
// Every stage stands for something the models could not do alone. The ones that stop catching anything are what a simpler studio leaves out.
@_spi(Internal) import SwilChainCore
import Foundation

public enum WorkTime {
    /// Stages that judge the work of another one.
    static let checks: Set<String> = ["verify", "qa", "device", "acceptance_gate", "audit"]
    /// After a check, both repair. As the first step of a small fix, `quick_fix` is how it is built.
    static let repairs: Set<String> = ["debug", "quick_fix"]
    /// Tests and builds, whether an agent ran them or the studio.
    private static let testing = "(kind='tool' AND instr(name,'apple_')>0 OR kind='step' AND name IN ('verify','device'))"

    private static func tenth(_ x: Double) -> JSON { .double((x * 10).rounded() / 10) }

    /// The items that ran in the last `days`, newest first: minutes of agents, tests and the studio itself, and what they waited for.
    public static func items(days: Double = 7, until: Double? = nil, limit: Int = 20) throws -> [JSON] {
        let end = until ?? now()
        let works = try DB.q("SELECT DISTINCT s.work_id id, w.title, w.project, w.state, w.kind FROM spans s JOIN work w ON w.id=s.work_id "
            + "WHERE s.kind='step' AND s.started>=? AND s.started<? ORDER BY s.work_id DESC LIMIT ?", end - days * 86400, end, limit)
        return try works.map { w in
            let id = w["id"].int
            let spans = try DB.q("SELECT kind, name, started, dur_s, COALESCE(input,0)+COALESCE(output,0) tokens, cost_usd, \(testing) testing FROM spans "
                + "WHERE work_id=? AND ended IS NOT NULL AND started<? AND (kind IN ('agent','step') OR \(testing)) ORDER BY started", id, end)
            func ran(_ step: String) -> Int { spans.filter { $0["kind"].s == "step" && $0["name"].s == step }.count }
            let agent = spans.filter { $0["kind"].s == "agent" }, tested = spans.filter { $0["testing"].truthy }
            let over = until == nil && ["done", "cancelled", "failed"].contains(w["state"].s), spent = try phases(id, over: over, until: end)
            let tests = elapsed(tested, until: end), agents = elapsed(spans.filter { $0["kind"].s == "agent" || $0["testing"].truthy }, until: end) - tests
            var out = w
            out["agents"] = tenth(agents / 60); out["tests"] = tenth(tests / 60); out["studio"] = tenth(max(0, spent["running", default: 0] - agents - tests) / 60)
            for k in ["owner", "quota", "queued", "paused"] { out[k] = tenth(spent[k, default: 0] / 60) }
            out["repairs"] = .int(ran("debug") + max(0, ran("quick_fix") - 1))
            out["tokens"] = .int(agent.reduce(0) { $0 + $1["tokens"].int }); out["cost"] = .double(agent.reduce(0) { $0 + $1["cost_usd"].dbl })
            return out
        }
    }

    /// The seconds in which at least one of these spans ran: agents ask for several things at once. They come in the order they began.
    static func elapsed(_ spans: [JSON], until end: Double = .infinity) -> Double {
        var sum = 0.0, done = 0.0
        for s in spans {
            let from = max(s["started"].dbl, done), to = min(end, s["started"].dbl + s["dur_s"].dbl)
            if to > from { sum += to - from; done = to }
        }
        return sum
    }

    /// Seconds in each phase of an item, from its audit events. The last one goes on until `end`, unless the item is `over`.
    private static func phases(_ id: Int, over: Bool, until end: Double) throws -> [String: Double] {
        let next: [String: String] = ["work.queued": "queued", "work.resume": "queued", "work.run_step": "queued", "work.retry": "queued", "work.retry_by_owner": "queued", "work.owner_verification": "queued",
                                      "work.recovered": "queued", "work.started": "running", "work.blocked": "owner",
                                      "work.waiting_approval": "owner", "approval.approved": "queued", "approval.denied": "queued", "work.paused": "paused", "work.waiting_quota": "quota", "work.pause": "paused", "work.stopped_by_owner": "paused",
                                      "work.done": "", "work.cancel": "", "work.cancelled": "", "work.failed": ""]
        var out: [String: Double] = [:], phase = "", since = 0.0
        let events = try DB.q("SELECT ts, event FROM audit WHERE work_id=? AND (event LIKE 'work.%' OR event LIKE 'approval.%') AND ts<=? ORDER BY seq", id, end).filter { next[$0["event"].s] != nil }
        for (i, e) in events.enumerated() {
            guard let to = next[e["event"].s] else { continue }
            var at = e["ts"].dbl
            // Found dead when the studio started again (a retry or a failure is written just before): it worked until its last sign of life.
            let found = e["event"].s == "work.recovered" || (i + 1 < events.count && events[i + 1]["event"].s == "work.recovered" && events[i + 1]["ts"].dbl - at < 5)
            if phase == "running", found {
                at = min(at, max(since, try DB.one("SELECT MAX(CASE WHEN ended<? THEN ended ELSE started END) t FROM spans WHERE work_id=? AND started<?", at, id, at)?["t"].dbl ?? 0))
            }
            if !phase.isEmpty { out[phase, default: 0] += max(0, at - since) }
            phase = to; since = e["ts"].dbl
        }
        if !phase.isEmpty, !over { out[phase, default: 0] += max(0, end - since) }
        return out
    }

    /// Each stage of the last `days`, the longest first: runs, minutes, share of all, tokens; for a check how often it sent the work back, and
    /// the minutes it takes to do so once.
    public static func stages(days: Double = 7, until: Double? = nil) throws -> [JSON] {
        let end = until ?? now(), from = end - days * 86400
        let rows = try DB.q("SELECT id, work_id, name, ok, dur_s FROM spans WHERE kind='step' AND ended IS NOT NULL AND started>=? AND started<? ORDER BY work_id, id", from, end)
        let used = try DB.q("SELECT CASE WHEN instr(name,':')>0 THEN substr(name,1,instr(name,':')-1) ELSE name END step, SUM(COALESCE(input,0)+COALESCE(output,0)) tokens, SUM(cost_usd) cost "
            + "FROM spans WHERE kind='agent' AND started>=? AND started<? GROUP BY 1", from, end)
        struct Stage { var runs = 0, failed = 0, caught = 0, secs = 0.0 }
        var by: [String: Stage] = [:]
        // Side by side or one after the other, the checks before a repair have caught something together; the last one is the one that said so.
        for (i, r) in rows.enumerated() {
            var s = by[r["name"].s] ?? Stage()
            s.runs += 1; s.secs += r["dur_s"].dbl
            if !r["ok"].truthy { s.failed += 1 }
            if checks.contains(r["name"].s), i + 1 < rows.count, rows[i + 1]["work_id"].int == r["work_id"].int, repairs.contains(rows[i + 1]["name"].s) { s.caught += 1 }
            by[r["name"].s] = s
        }
        let all = max(0.001, by.values.reduce(0) { $0 + $1.secs })
        return by.sorted { ($0.value.secs, $1.key) > ($1.value.secs, $0.key) }.map { name, s in
            let u = used.first { $0["step"].s == name } ?? [:]
            return ["step": J(name), "runs": .int(s.runs), "failed": .int(s.failed), "minutes": tenth(s.secs / 60), "share": tenth(s.secs / all * 100), "checks": .bool(checks.contains(name)),
                    "caught": .int(s.caught), "per_catch": s.caught > 0 ? tenth(s.secs / 60 / Double(s.caught)) : .null, "tokens": .int(u["tokens"].int), "cost": .double(u["cost"].dbl)]
        }
    }

    /// What a stage is worth, in words.
    public static func verdict(_ s: JSON) -> String {
        guard s["checks"].truthy else { return "" }
        if s["caught"].int > 0 { return "sent back \(s["caught"].int)×, \(spoken(s["per_catch"].dbl)) each" }
        return s["minutes"].dbl < 2 || s["share"].dbl < 3 ? "nothing, but costs little" : s["runs"].int < 10 ? "nothing yet" : "nothing in \(s["runs"].int) runs: still needed?"
    }

    /// 20 s, 9 min, 16.7 h.
    public static func spoken(_ minutes: Double) -> String { minutes < 1 ? "\(Int((minutes * 60).rounded())) s" : minutes < 90 ? "\(Int(minutes.rounded())) min" : String(format: "%.1f h", minutes / 60) }

    /// A number of the trend with its unit: 9 min, 2.4, 33%, 199k.
    public static func value(_ x: Double, _ unit: String) -> String {
        switch unit {
        case "min": return spoken(x)
        case "%": return x > 0 && x < 1 ? "<1%" : "\(Int(x.rounded()))%"
        case "tokens": return x >= 1_000_000 ? String(format: "%.1fM", x / 1e6) : x >= 1000 ? "\(Int((x / 1000).rounded()))k" : "\(Int(x))"
        default: return x == x.rounded() ? "\(Int(x))" : String(format: "%.1f", x)
        }
    }

    /// The numbers a change of the studio is judged by, for the last `days` and the same time before. `few`: fewer than five items on a side,
    /// where one unusual item decides.
    public static func trend(days: Double = 7) throws -> [JSON] {
        let t = now(), split = [try items(days: days, limit: 500), try items(days: days, until: t - days * 86400, limit: 500)]
        func middle(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        func active(_ i: JSON) -> Double { i["agents"].dbl + i["tests"].dbl + i["studio"].dbl }
        let numbers: [(String, String, String, Bool, ([JSON]) -> Double)] = [
            ("minutes", "Work per item", "min", true, { middle($0.map(active)) }),
            ("repairs", "Repairs per item", "", true, { l in l.isEmpty ? 0 : Double(l.reduce(0) { $0 + $1["repairs"].int }) / Double(l.count) }),
            ("first", "Right first time", "%", false, { l in l.isEmpty ? 0 : Double(l.filter { $0["repairs"].int == 0 }.count) / Double(l.count) * 100 }),
            ("tests", "Time in tests", "%", true, { l in let a = l.reduce(0) { $0 + active($1) }; return a > 0 ? l.reduce(0) { $0 + $1["tests"].dbl } / a * 100 : 0 }),
            ("tokens", "Tokens per item", "tokens", true, { middle($0.map { $0["tokens"].dbl }) }),
        ]
        return numbers.map { id, label, unit, less, of in
            ["id": J(id), "label": J(label), "unit": J(unit), "less_is_better": .bool(less), "now": tenth(of(split[0])), "before": tenth(of(split[1])),
             "n": .int(split[0].count), "n_before": .int(split[1].count), "few": .bool(split[0].count < 5 || split[1].count < 5)]
        }
    }

    /// For `studio diag time` and the owner's tool.
    static func lines() throws -> [String] {
        let trends = try trend().map { m in
            let u = m["unit"].s
            return "\(m["label"].s): \(value(m["now"].dbl, u))" + (m["n_before"].int == 0 ? "" : ", before \(value(m["before"].dbl, u))") + (m["few"].truthy ? " (\(m["n"].int) and \(m["n_before"].int) items: too few to compare)" : "")
        }
        let stages = try stages().map { s in "\(s["step"].s): \(spoken(s["minutes"].dbl)), \(value(s["share"].dbl, "%")), \(Diag.count(s["runs"].int, "run"))" + (verdict(s).isEmpty ? "" : ", " + verdict(s)) }
        let items = try items(limit: 8).map { i -> String in
            func list(_ of: [(String, String)]) -> String { of.filter { i[$0.1].dbl > 0 }.map { "\($0.0) \(spoken(i[$0.1].dbl))" }.joined(separator: ", ") }
            let waits = list([("for you", "owner"), ("for quota", "quota"), ("in the queue", "queued"), ("paused", "paused")])
            return "#\(i["id"].int) \(i["title"].s.cut(50)): " + list([("agents", "agents"), ("tests", "tests"), ("studio", "studio")]) + "; \(Diag.count(i["repairs"].int, "repair"))" + (waits.isEmpty ? "" : "; waited " + waits)
        }
        return trends + stages + items
    }
}
