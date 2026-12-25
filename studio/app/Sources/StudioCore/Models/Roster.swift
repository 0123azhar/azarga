// The crew: where the next run of each specialist would go and why, how its runs have held up, which tools it used, and what a limit
// would have meant for the work so far. It only reads what the studio recorded, and asks no model.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Roster {
    /// The steps of the pipeline that an agent takes, in their order, with the kind of task each is (as Workflow dispatches them).
    static let steps = [("research", "research"), ("plan", "plan"), ("build", "build"), ("qa", "qa"), ("package", "release")]

    /// Everything the Specialists page and the Run settings panel show, for everywhere, one app, one OS, or one app on one OS.
    public static func report(app: String = "", os: String = "") throws -> JSON {
        ["app": J(app), "os": J(os), "crew": .array(try crew(app: app, os: os)), "now": try now(app: app, running: Scheduler.isRunning()), "marks": try marks(),
         "room": .array(try Quota.grouped { ["win": $0["win"], "used": $0["used_pct"], "resets": $0["resets_at"], "label": $0["label"], "billing": $0["billing"],
                                              "kept": .double(Quota.reserve($0["win"].s))] })]
    }

    // ---------------------------------------------------------------- who
    /// Every specialist in the order of the pipeline. `serves`: works on this app, or on any of the apps when none is named.
    static func crew(app: String = "", os: String = "") throws -> [JSON] {
        let project = app.isEmpty ? nil : try DB.project(app)
        let apps = try project.map { [$0] } ?? DB.q("SELECT * FROM projects WHERE state<>'cancelled'").map { try DB.project($0["slug"].str) ?? $0 }
        let place: JSON = project ?? ["slug": "", "kind": "app", "platforms": os.isEmpty ? [] : [J(os)], "policy": [:], "repo": ""]
        let serving = Set(try apps.flatMap { p in try steps.map { try Experts.pickSpecialist($0.1, p["kind"].s, p["platforms"].strings).0 } })
        let routes = try DB.q("SELECT specialist, provider, model, SUM(outcome='verified') held, SUM(outcome='rejected') back, SUM(outcome='failed') failed, "
            + "SUM(node='qa' AND outcome='verified') reviews, SUM(node='qa' AND outcome='verified' AND outcome_detail='fail') found FROM routing "
            + "WHERE provider<>'' AND outcome IN ('verified','rejected','failed') GROUP BY 1,2,3")
        let done = try DB.q("SELECT role, provider, model, ended-started secs, tokens FROM steps WHERE state='done' AND ended IS NOT NULL")
        let agents = try DB.q("SELECT id, name FROM spans WHERE kind='agent'"), uses = try DB.q("SELECT parent, name, COUNT(*) n, SUM(ok=0) bad FROM spans WHERE kind='tool' AND parent IS NOT NULL GROUP BY 1,2")
        let whose = Dictionary(agents.map { ($0["id"].int, $0["name"].s.components(separatedBy: ":").last ?? "") }) { a, _ in a }
        let roles = MCPServer.assignmentState()["roles"].arr

        let builder = try Experts.pickSpecialist("build", place["kind"].s, place["platforms"].strings).0
        let history = try Experts.History.read()
        let build = try next(builder, place, os: os, avoid: nil, history), author = [build["provider"].s, build["then"]["provider"].s].first { !$0.isEmpty }
        let order = { (s: Specialist) in steps.firstIndex { s.handles.contains($0.1) } ?? steps.count }
        return try Experts.specialists.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map { _, s in
            let record = routes.filter { $0["specialist"].s == s.name }.map { r -> JSON in
                let runs = done.filter { $0["role"].s == s.name && $0["provider"].s == r["provider"].s && $0["model"].s == r["model"].s }
                let fresh = runs.map { (JSON.parse($0["tokens"].s) ?? [:]) }.map { $0["input"].dbl + $0["output"].dbl }.filter { $0 > 0 }
                return ["provider": r["provider"], "model": r["model"], "held": r["held"], "back": r["back"], "failed": r["failed"],
                        "decided": .int(r["held"].int + r["back"].int + r["failed"].int), "reviews": r["reviews"], "found": r["found"],
                        "tokens": J(Adaptive.percentile(fresh, 0.5).map { Int($0) }), "minutes": J(Adaptive.percentile(runs.map { $0["secs"].dbl / 60 }, 0.5))]
            }.sorted { ($0["decided"].int, $1["model"].s) > ($1["decided"].int, $0["model"].s) }
            var used: [String: (n: Int, bad: Int)] = [:]
            for u in uses where whose[u["parent"].int] == s.name {
                let name = Patterns.own(u["name"].s)
                used[name, default: (0, 0)].n += u["n"].int; used[name, default: (0, 0)].bad += u["bad"].int
            }
            let role = roles.first { $0["role"].s == s.mcp } ?? [:], on = Set(role["tools"].strings)
            let tools = role["available"].strings.map { t -> JSON in ["name": J(t), "on": .bool(on.contains(t)), "used": .int(used[t]?.n ?? 0), "bad": .int(used[t]?.bad ?? 0)] }
                .sorted { ($0["used"].int, $1["name"].s) > ($1["used"].int, $0["name"].s) }
            return ["name": J(s.name), "role": J(s.mcp), "steps": J(steps.filter { s.handles.contains($0.1) }.map(\.0)), "serves": .bool(serving.contains(s.name)),
                    "only": J(s.productKinds?.sorted() ?? []), "prompt": J(s.prompt), "write": J(app.isEmpty ? s.write : Experts.writeScope(place, s.name)),
                    "custom": .bool(!Experts.builtInSpecialists.contains { $0.name == s.name }),
                    "next": try next(s.name, place, os: os, avoid: s.mcp == "qa" ? author : nil, history), "record": .array(record), "verdict": J(verdict(record)),
                    "runs": .int(whose.values.filter { $0 == s.name }.count), "tools": .array(tools)]
        }
    }

    /// Where this specialist's next run would go, by the router's own rules. The reviewer avoids the provider of the author.
    static func next(_ name: String, _ project: JSON, os: String, avoid: String?, _ history: Experts.History) throws -> JSON {
        guard let s = Experts.specialist(name) else { throw StudioError.value("unknown specialist \(name)") }
        let (node, kind) = steps.first { s.handles.contains($0.1) } ?? ("build", "build")
        let work: JSON = ["project": project["slug"], "payload": os.isEmpty ? [:] : ["platform": J(os)]]
        let usual = try Experts.pickSpecialist(kind, project["kind"].s, project["platforms"].strings).0      // asked for by nobody, as the workflow does it
        let g = try Experts.weigh(work, project, node, kind, avoidProvider: avoid, specialist: usual == name ? nil : name, history: history)
        let candidates = g.scores.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map { p, score -> JSON in
            ["provider": J(p), "model": J(Models.model(p, g.tier, g.chosen)), "effort": J(Models.effort(p, g.tier, g.chosen).0), "score": .double(score), "headroom": g.states[p]["headroom"],
             "held": .int(g.verified[p]?.0 ?? 0), "decided": .int(g.verified[p]?.1 ?? 0), "learned": J(g.predicted[p]), "same": .bool(p == avoid)]
        }
        let skipped = g.skipped.map { line -> JSON in
            let at = line.range(of: ": "), p = at.map { String(line[..<$0.lowerBound]) } ?? line
            let why = at.map { String(line[$0.upperBound...]) } ?? ""
            // Only a provider that waits for its plan comes back by itself; one that the app does not allow has a full plan by chance.
            return ["provider": J(p), "why": J(why), "until": why == g.states[p]["reason"].s ? g.states[p]["until"] : .null]
        }
        let back = g.provider != nil ? nil : skipped.filter { $0["until"].dbl > 0 }.min { $0["until"].dbl < $1["until"].dbl }, later = back?["provider"].s ?? ""
        return ["step": J(node), "provider": J(g.provider ?? ""), "model": J(g.model), "tier": J(g.tier), "effort": J(g.effort), "source": J(g.chosen.source), "failover": .bool(g.provider != nil && g.pinnedDown),
                "why": J(g.reason), "avoid": J(avoid), "candidates": .array(candidates), "skipped": .array(skipped),
                "until": back?["until"] ?? .null,
                "then": back == nil ? .null : ["provider": J(later), "model": J(Models.model(later, g.tier, g.chosen)), "effort": J(Models.effort(later, g.tier, g.chosen).0)]]
    }

    /// Whether the record can tell the models apart: only when what chance could make of the two shares does not overlap (Wilson, 95%).
    static func verdict(_ record: [JSON]) -> String {
        let r = record.filter { $0["reviews"].int == 0 && $0["decided"].int > 0 }
        guard r.count > 1 else { return "" }
        func range(_ j: JSON) -> (low: Double, high: Double) {
            let n = j["decided"].dbl, p = j["held"].dbl / n, z = 1.96, d = 1 + z * z / n
            let mid = (p + z * z / (2 * n)) / d, half = z * (p * (1 - p) / n + z * z / (4 * n * n)).squareRoot() / d
            return (mid - half, mid + half)
        }
        let best = r.max { range($0).low < range($1).low }!
        guard let worse = r.filter({ range($0).high < range(best).low }).max(by: { $0["decided"].int < $1["decided"].int }) else { return "Too few runs to say which model does better here." }
        return "\(best["model"].s) held more often: \(best["held"].int) of \(best["decided"].int) runs, \(worse["model"].s) \(worse["held"].int) of \(worse["decided"].int)."
    }

    // ---------------------------------------------------------------- limits
    /// What the work so far says about each limit: the tokens of every item, those of its reviews, and in which round each repair that passed was made.
    static func marks() throws -> JSON {
        var all: [Int: Int] = [:], qa: [Int: Int] = [:]
        for r in try DB.q("SELECT work_id, node, tokens FROM steps") {
            let u = JSON.parse(r["tokens"].str) ?? [:], n = u["input"].int + u["output"].int
            guard n > 0 else { continue }
            all[r["work_id"].int, default: 0] += n
            if r["node"].s == "qa" { qa[r["work_id"].int, default: 0] += n }
        }
        // Counted as the workflow counts them: the repairs of failing checks and those of a review each have the limit for themselves, and a call
        // that failed is made again in the same round. What came before a repair tells which it is: a build or a repair that did not pass left
        // failing checks, anything else had passed them.
        var rounds: [Int: (checks: Int, review: Int, failing: Bool)] = [:], good: [Int] = []
        for r in try DB.q("SELECT work_id, node, outcome FROM routing WHERE node IN ('build','quick_fix','debug','qa','audit') AND outcome IN ('verified','rejected') ORDER BY id") {
            let id = r["work_id"].int, node = r["node"].s, passed = r["outcome"].s == "verified"
            var at = rounds[id] ?? (0, 0, true)
            switch node {
            case "build", "quick_fix": at = (0, 0, true)
            case "debug":
                if at.failing { at.checks += 1 } else { at.review += 1 }
                if passed { good.append(at.failing ? at.checks : at.review) }
                at.failing = !passed
            default: at.failing = false
            }
            rounds[id] = at
        }
        return ["work_token_budget": J(all.values.sorted()), "node_token_budget.qa": J(qa.values.sorted()), "debug_rounds": J(good.sorted())]
    }

    /// What a value of a limit would have meant for that work, in one sentence; "" where nothing recorded can say it.
    public static func meaning(_ key: String, _ value: Int, _ marks: JSON) -> String {
        let m = marks[key].arr.map(\.int), n = m.count
        guard let most = m.max() else { return "" }
        if key == "debug_rounds" {
            guard value > 0 else { return "No repairs: \(n) that passed would not have been tried." }
            return "\(m.filter { $0 <= value }.count) of \(n) repairs that passed did so " + (value == 1 ? "in the first round." : "in the first \(value) rounds.")
        }
        let largest = WorkTime.value(Double(most), "tokens"), over = m.filter { $0 > value }.count
        if n == 1 { return "The only item so far took \(largest)." }
        if value == 0 { return "No cap. The largest of \(n) items took \(largest)." }
        return over > 0 ? "\(over) of \(n) items took more than this." : "None of \(n) items took more than this. The largest took \(largest)."
    }

    // ---------------------------------------------------------------- now
    /// The agents at work, with what their items have spent of their budgets, and the item that starts next. A step that a stopped studio left
    /// behind still says "running" in the database, so `running` tells whether a studio really runs.
    static func now(app: String = "", running: Bool) throws -> JSON {
        let rows = !running ? [] : try DB.q("SELECT s.work_id work, s.project app, s.node step, s.role specialist, s.provider, s.model, s.effort, s.started, w.title, w.payload FROM steps s "
            + "JOIN work w ON w.id=s.work_id WHERE s.state='running' AND w.state='running' AND (?='' OR s.project=?) ORDER BY s.id", app, app)
        let line = try Scheduler.line(StudioCore.now()).filter { app.isEmpty || $0["project"].s == app }
        return ["running": .array(try rows.map { r in
            var r = r
            let spent = try DB.q("SELECT tokens FROM steps WHERE work_id=?", args: [r["work"].int]).map { JSON.parse($0["tokens"].str) ?? [:] }.reduce(0) { $0 + $1["input"].int + $1["output"].int }
            r["spent"] = .int(spent)
            r["cap"] = .int((r["payload"].str.flatMap { JSON.parse($0) } ?? r["payload"])["token_budget"].optInt ?? Config.get("work_token_budget").int)
            r["payload"] = nil
            return r
        }), "waiting": .int(line.count), "next": line.first.map { ["work": $0["id"], "app": $0["project"], "title": $0["title"]] } ?? .null]
    }

    // ---------------------------------------------------------------- the command line
    /// The same for `studio models crew`: one line each, or everything about one.
    static func lines(_ name: String?, app: String, os: String) throws -> [String] {
        let all = try crew(app: app, os: os)
        guard let name else {
            return all.filter { $0["serves"].truthy }.map { m in "\(CLI.pad(m["name"].s, 18)) \(CLI.pad(m["steps"].strings.joined(separator: "+"), 9)) next: \(target(m["next"])); \(held(m))" }
        }
        guard let m = all.first(where: { $0["name"].s == name }) else { throw StudioError.value("unknown specialist \(name) (have: \(all.map { $0["name"].s }.joined(separator: ", ")))") }
        let tools = m["tools"].arr, idle = tools.filter { $0["on"].truthy && $0["used"].int == 0 }.map { $0["name"].s }
        return ["next: \(target(m["next"]))", "why: \(m["next"]["why"].s)"]
            + m["next"]["skipped"].arr.map { "\($0["provider"].s): \($0["why"].s)" }
            + m["record"].arr.map { r in "\(r["provider"].s)/\(r["model"].s): " + (r["reviews"].int > 0 ? "\(r["reviews"].int) reviews, \(r["found"].int) sent the work back"
                : "held \(r["held"].int) of \(r["decided"].int)") + "; usually \(WorkTime.spoken(r["minutes"].dbl)), \(WorkTime.value(r["tokens"].dbl, "tokens")) fresh tokens" }
            + (m["verdict"].s.isEmpty ? [] : [m["verdict"].s])
            + ["tools in \(m["runs"].int) runs: " + tools.filter { $0["used"].int > 0 }.prefix(12).map { "\($0["name"].s) \($0["used"].int)" + ($0["bad"].int > 0 ? " (\($0["bad"].int) failed)" : "") }.joined(separator: ", ")]
            + (idle.isEmpty ? [] : ["on, never used: " + idle.joined(separator: ", ")])
    }
    private static func target(_ n: JSON) -> String {
        n["provider"].s.isEmpty ? "nobody can take it" + (n["until"].isNull ? "" : " until \(CLI.when(n["until"])), then \(n["then"]["provider"].s)/\(n["then"]["model"].s) at \(n["then"]["effort"].s)") : "\(n["provider"].s)/\(n["model"].s) at \(n["effort"].s)" + (n["source"].s.isEmpty ? "" : " (\(n["source"].s))")
    }
    private static func held(_ m: JSON) -> String {
        let r = m["record"].arr, reviews = r.reduce(0) { $0 + $1["reviews"].int }, n = r.reduce(0) { $0 + $1["decided"].int }
        return n == 0 ? "no runs yet" : reviews > 0 ? "\(reviews) reviews, \(r.reduce(0) { $0 + $1["found"].int }) sent back" : "held \(r.reduce(0) { $0 + $1["held"].int }) of \(n)"
    }
}
