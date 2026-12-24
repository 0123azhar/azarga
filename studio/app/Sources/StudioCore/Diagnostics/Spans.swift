// Structured tracing: spans table holding work → step → agent call → tool call, with durations, tokens, provider and errors.
@_spi(Internal) import SwilChainCore
import Foundation

/// The studio's tracing facade: the static API below forwards to `Wiring.tracer`, a SQLiteTracer over the spans table of studio.db.
public enum Spans {}

extension Spans {
    static var current: Int? { Wiring.tracer.current }
    static func push(_ id: Int) { Wiring.tracer.push(id) }
    static func pop() { Wiring.tracer.pop() }

    @discardableResult
    public static func open(_ kind: String, _ name: String, work: Int? = nil, project: String? = nil, parent: Int? = nil,
                            provider: String? = nil, model: String? = nil, ref: String? = nil, started: Double? = nil) -> Int {
        Wiring.tracer.open(kind, name, SpanAttributes(run: work, scope: project, provider: provider, model: model, ref: ref), parent: parent, started: started)
    }

    public static func close(_ id: Int, ok: Bool, error: String = "", usage: JSON = [:], cost: Double? = nil,
                             provider: String? = nil, model: String? = nil, ended: Double? = nil) {
        Wiring.tracer.close(id, SpanEnd(ok: ok, error: error, usage: usage, costUsd: cost, provider: provider, model: model, ended: ended))
    }

    /// A stop that is not a failure: the run waits for the owner, a quota reset or a resume and continues later.
    static func waiting(_ e: Error) -> Bool { (e as? StudioError)?.isSuspension ?? (e is Workflow.Again) }

    /// Run `body` inside a span that becomes the parent of spans opened meanwhile. Waits (approval, quota, pause) close it ok
    /// with a "waiting:" note, so they are not counted as failures and the resumed step is not counted as a retry.
    public static func with<T>(_ kind: String, _ name: String, work: Int? = nil, project: String? = nil, ref: String? = nil, _ body: () throws -> T) rethrows -> T {
        try Wiring.tracer.with(kind, name, SpanAttributes(run: work, scope: project, ref: ref), body)
    }

    /// The open root span of a work item, created on first run; a resumed run reuses it.
    static func workRoot(_ workId: Int, _ project: String, _ title: String) -> Int { Wiring.tracer.root(run: workId, scope: project, name: title) }

    /// The next run of the item is a new one, and takes over no check of this one (`TestRuns.known`).
    static func endRun(_ workId: Int) {
        for open in (try? DB.q("SELECT id FROM spans WHERE work_id=? AND kind='work' AND ended IS NULL", workId)) ?? [] { close(open["id"].int, ok: true) }
    }

    /// Record tool calls reported by a provider stream as children of an agent span.
    static func tools(_ calls: [JSON], parent: Int, work: Int?, project: String?, provider: String) {
        Wiring.tracer.tools(calls, parent: parent, SpanAttributes(run: work, scope: project, provider: provider))
    }

    /// Record attempts the retry wrapper repeated as failed children of an agent span.
    static func retries(_ errors: [String], parent: Int, work: Int?, project: String?, provider: String) {
        Wiring.tracer.retries(errors, parent: parent, SpanAttributes(run: work, scope: project, provider: provider))
    }

    /// Indented tree of a work item's spans with duration, tokens, cost and errors.
    public static func tree(_ workId: Int) throws -> [String] { try Wiring.tracer.tree(run: workId) }

    /// Where one work item's tokens went, from its step rows: totals, by node, by model and per round (key "node:attempt").
    /// fresh = input + output (cached reads are cheap and counted apart); usd = provider-reported cost (subscription Codex reports none).
    public static func workCost(_ workId: Int) -> JSON {
        let rows = (try? DB.q("SELECT node, key, provider, model, tokens, cost_usd FROM steps WHERE work_id=? ORDER BY id", workId)) ?? []
        struct A { var runs = 0, fresh = 0, cached = 0, output = 0; var usd = 0.0, priced = 0 }
        var tot = A(), node: [String: A] = [:], model: [String: A] = [:], round: [String: A] = [:], order: [String] = []
        func add(_ a: inout A, _ u: JSON, _ c: Double?) {
            a.runs += 1; a.fresh += u["input"].int + u["output"].int; a.cached += u["cached"].int; a.output += u["output"].int
            if let c { a.usd += c; a.priced += 1 }
        }
        for r in rows {
            let u = JSON.parse(r["tokens"].str) ?? [:], c = r["cost_usd"].optDbl
            let m = "\(r["provider"].s)/\(r["model"].s.isEmpty ? "default" : r["model"].s)", k = firstNonEmpty(r["key"].s, r["node"].s)
            add(&tot, u, c); add(&node[r["node"].s, default: A()], u, c); add(&model[m, default: A()], u, c)
            if round[k] == nil { order.append(k) }
            add(&round[k, default: A()], u, c)
        }
        func j(_ name: String, _ key: String, _ a: A) -> JSON {
            [key: J(name), "runs": .int(a.runs), "fresh": .int(a.fresh), "cached": .int(a.cached), "output": .int(a.output),
             "usd": a.priced > 0 ? .double((a.usd * 100).rounded() / 100) : .null]
        }
        let big = { (d: [String: A]) in d.sorted { $0.value.fresh > $1.value.fresh } }
        return ["work": .int(workId), "total": j("total", "name", tot),
                "by_node": .array(big(node).map { j($0.key, "node", $0.value) }), "by_model": .array(big(model).map { j($0.key, "model", $0.value) }),
                "by_round": .array(order.map { j($0, "round", round[$0]!) })]
    }

    /// One line for progress lists: "1.27M fresh · qa 610k ×17, debug 320k ×10, build 70k · $4.20 reported".
    /// Where the time of an item went: the agents without the tests they ran, all test runs and checks, and the waiting in between.
    static func timeLine(_ workId: Int) -> String {
        guard let r = try? DB.one("""
            SELECT SUM(CASE WHEN kind='work' THEN dur_s END) all_s, SUM(CASE WHEN kind='step' THEN dur_s END) steps, SUM(CASE WHEN kind='agent' THEN dur_s END) agents,
              SUM(CASE WHEN kind='step' AND name IN ('verify','device') THEN dur_s END) checks, SUM(CASE WHEN kind='tool' AND instr(name, 'apple_') > 0 THEN dur_s END) tests
            FROM spans WHERE work_id=? AND ended IS NOT NULL
            """, workId) else { return "" }
        let parts = [("agents", r["agents"].dbl - r["tests"].dbl), ("tests", r["tests"].dbl + r["checks"].dbl), ("waiting", r["all_s"].dbl - r["steps"].dbl)]
        return parts.map { ($0.0, Int(($0.1 / 60).rounded())) }.filter { $0.1 > 0 }.map { "\($0.0) \($0.1) min" }.joined(separator: ", ")
    }

    public static func costLine(_ workId: Int) -> String {
        let c = workCost(workId), t = c["total"]
        guard t["runs"].int > 0 else { return "" }
        func k(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.2fM", Double(n) / 1e6) : n >= 1000 ? "\(n / 1000)k" : "\(n)" }
        let nodes = c["by_node"].arr.prefix(3).map { "\($0["node"].s) \(k($0["fresh"].int))" + ($0["runs"].int > 1 ? " ×\($0["runs"].int)" : "") }
        return "\(k(t["fresh"].int)) fresh tokens: " + nodes.joined(separator: ", ") + (t["usd"].isNull ? "" : String(format: " · $%.2f reported", t["usd"].dbl))
    }

    /// Per-step run health over the last `days`: runs, failures, retries (a step re-run in the same work item),
    /// provider switches (agent calls in one work item moving to another provider), tokens, cost and time.
    public static func stats(days: Double = 7, project: String? = nil) throws -> JSON {
        let since = now() - days * 86400
        let rows = try DB.q("SELECT work_id, kind, name, provider, ok, ended, dur_s, input, cached, output, cost_usd FROM spans "
            + "WHERE started>=? AND kind IN ('step','agent') AND (? IS NULL OR project=?) ORDER BY id", since, project, project)
        struct Agg { var runs = 0, fails = 0, retries = 0, input = 0, cached = 0, output = 0; var cost = 0.0, dur = 0.0 }
        var steps: [String: Agg] = [:]
        var agentCalls = 0, agentFails = 0, failed: Set<String> = []
        var tot = Agg()
        for r in rows {
            let w = r["work_id"].int, done = !r["ended"].isNull
            if r["kind"].s == "step" {
                var a = steps[r["name"].s] ?? Agg()
                a.runs += 1
                let key = "\(w):\(r["name"].s)"
                if failed.contains(key) { a.retries += 1; failed.remove(key) }   // a re-run after a real failure (not after a wait)
                if done && !r["ok"].truthy { a.fails += 1; failed.insert(key) }
                a.dur += r["dur_s"].dbl
                steps[r["name"].s] = a
            } else {
                agentCalls += 1
                if done && !r["ok"].truthy { agentFails += 1 }
                // tokens/cost belong to the step the agent ran under: name is "<step>:<expert>"
                let step = String(r["name"].s.split(separator: ":").first ?? "")
                var a = steps[step] ?? Agg()
                a.input += r["input"].int; a.cached += r["cached"].int; a.output += r["output"].int; a.cost += r["cost_usd"].dbl
                steps[step] = a
                tot.input += r["input"].int; tot.cached += r["cached"].int; tot.output += r["output"].int; tot.cost += r["cost_usd"].dbl
            }
        }
        // switches come from the audit trail (decide deliberately uses another provider, so comparing providers would over-count)
        let switches = try DB.one("SELECT COUNT(*) n FROM audit WHERE event='provider.switched' AND ts>=? AND (? IS NULL OR project=?)", since, project, project)?["n"].int ?? 0
        let callRetries = try DB.one("SELECT COUNT(*) n FROM spans WHERE kind='retry' AND started>=? AND (? IS NULL OR project=?)", since, project, project)?["n"].int ?? 0
        let list = steps.filter { $0.value.runs > 0 || $0.value.input > 0 }
            .sorted { ($0.value.input + $0.value.output) > ($1.value.input + $1.value.output) }
            .map { k, a -> JSON in ["step": J(k), "runs": J(a.runs), "failures": J(a.fails), "retries": J(a.retries),
                                    "input": J(a.input), "cached": J(a.cached), "output": J(a.output),
                                    "cost_usd": J((a.cost * 10000).rounded() / 10000), "avg_s": J(a.runs > 0 ? (a.dur / Double(a.runs)).rounded() : 0)] }
        let stepRuns = steps.values.reduce(0) { $0 + $1.runs }, stepFails = steps.values.reduce(0) { $0 + $1.fails }
        // How long an item takes, and how much of that the tests are: what a change of the workflow has to be measured by.
        let per = try DB.q("SELECT SUM(dur_s) s FROM spans WHERE started>=? AND kind='step' AND (? IS NULL OR project=?) GROUP BY work_id HAVING s>0 ORDER BY s", since, project, project).map { $0["s"].dbl }
        let tests = try DB.one("SELECT SUM(dur_s) s FROM spans WHERE started>=? AND (? IS NULL OR project=?) AND (kind='tool' AND instr(name,'apple_')>0 OR kind='step' AND name IN ('verify','device'))", since, project, project)?["s"].dbl ?? 0
        let all = per.reduce(0, +)
        return ["item_min": J(per.isEmpty ? 0 : (per[per.count / 2] / 6).rounded() / 10), "tests_pct": J(all > 0 ? (tests / all * 100).rounded() : 0),
                "days": J(days), "works": J(Set(rows.map { $0["work_id"].int }).count), "step_runs": J(stepRuns),
                "failure_rate": J(stepRuns > 0 ? (Double(stepFails) / Double(stepRuns) * 1000).rounded() / 10 : 0),
                "retries": J(steps.values.reduce(0) { $0 + $1.retries }), "provider_switches": J(switches), "call_retries": J(callRetries),
                "agent_calls": J(agentCalls), "agent_failures": J(agentFails),
                "input": J(tot.input), "cached": J(tot.cached), "output": J(tot.output), "cost_usd": J((tot.cost * 10000).rounded() / 10000),
                "steps": J(list)]
    }
}

extension Spans {
    /// Latest provider switches (failover), newest first: {ts, work, project, node, from, to, why}.
    public static func recentSwitches(_ limit: Int = 5) throws -> [JSON] {
        try DB.q("SELECT ts, work_id, project, data FROM audit WHERE event='provider.switched' ORDER BY seq DESC LIMIT ?", limit).map { r in
            let d = JSON.parse(r["data"].s) ?? [:]
            return ["ts": r["ts"], "work": r["work_id"], "project": r["project"], "node": d["node"], "from": d["from"], "to": d["to"], "why": d["why"]]
        }
    }
}
