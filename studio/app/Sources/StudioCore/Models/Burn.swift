// How the plans are used up: the curve of every window since it began, what ran meanwhile, when it will be full, when work can go on,
// and where the tokens of the studio's own runs went. It only reads what the studio recorded, and asks no provider and no model.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Burn {
    // ---------------------------------------------------------------- one window
    /// Two readings belong to one window when they name the same end; providers move it by some seconds.
    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 600 }

    /// A window from its beginning to its reset. `readings` and `runs` may reach further back; what is not of this window is left out.
    /// `points` are [time, used %], only where the curve bends. `share` says how many points came while an agent of the studio ran, how many
    /// while none did, and how many were there at the first reading; `since` is when the provider set the count back, if it did. `pace` is null when there is too little to say.
    static func window(_ win: String, used: Double, resets: Double, kept: Double, readings: [JSON], runs: [JSON], at t: Double) -> JSON {
        let lasts = Quota.length(win) ?? 0, from = resets - lasts
        let mine = readings.filter { same($0["resets_at"].dbl, resets) && $0["ts"].dbl >= from - 600 && $0["ts"].dbl <= t }
            .map { (at: max(from, $0["ts"].dbl), used: $0["used_pct"].dbl) }.sorted { $0.at < $1.at }
        let marks = runs.map { (max(from, $0["started"].dbl), min(t, $0["ended"].optDbl ?? t), $0) }.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }

        var points: [(at: Double, used: Double)] = []
        for p in mine + [(t, used)] {
            if points.count > 1, points[points.count - 1].used == p.used, points[points.count - 2].used == p.used { points[points.count - 1].at = p.at } else if points.last?.at != p.at { points.append(p) }
        }

        // The studio's runs side by side count once.
        var busy: [(Double, Double)] = []
        for m in marks { if let last = busy.last, m.0 <= last.1 { busy[busy.count - 1].1 = max(last.1, m.1) } else { busy.append((m.0, m.1)) } }
        // Since the provider set the count back, if it did.
        let count = Array(mine[restart(mine)...]), before = count.first?.used ?? 0
        var top = before, studio = 0.0, rest = 0.0
        for (a, b) in zip(count, count.dropFirst()) where b.used > top {
            let ran = busy.reduce(0) { $0 + max(0, min($1.1, b.at) - max($1.0, a.at)) }, part = b.at > a.at ? min(1, ran / (b.at - a.at)) : 0
            studio += (b.used - top) * part; rest += (b.used - top) * (1 - part); top = b.used
        }

        var strips: [JSON] = []
        for m in marks {
            if let last = strips.last, last["work"].int == m.2["work_id"].int, last["app"].s == m.2["project"].s, m.0 - last["to"].dbl < max(600, lasts / 300) {
                strips[strips.count - 1]["to"] = .double(max(last["to"].dbl, m.1)); strips[strips.count - 1]["n"] = J(last["n"].int + 1)
            } else { strips.append(["from": .double(m.0), "to": .double(m.1), "app": J(m.2["project"].s), "work": J(m.2["work_id"].int), "title": J(m.2["title"].s), "n": 1]) }
        }
        return ["win": J(win), "name": J(Quota.windowName(win)), "used": .double(used), "kept": .double(kept), "from": .double(from), "to": .double(resets), "at": .double(t),
                "points": .array(points.map { [.double($0.at), .double($0.used)] }), "runs": .array(strips),
                "share": ["studio": .double(round1(studio)), "rest": .double(round1(rest)), "before": .double(round1(before)), "since": restart(mine) > 0 ? .double(count[0].at) : .null],
                "pace": pace(mine, used: used, from: from, to: resets, full: 100 - kept, lasts: lasts, at: t)]
    }

    /// Where the count begins that is still going on: at the last reading that fell by more than a correction does, or at the first one.
    private static func restart(_ mine: [(at: Double, used: Double)]) -> Int { mine.indices.dropFirst().last { mine[$0].used < mine[$0 - 1].used - 5 } ?? 0 }

    /// How fast it was used in the last day (in the last hour for a window shorter than a day), and what that leads to.
    private static func pace(_ mine: [(at: Double, used: Double)], used: Double, from: Double, to: Double, full: Double, lasts: Double, at t: Double) -> JSON {
        let span = lasts >= 86400 ? 86400.0 : 3600.0, back = restart(mine), begun = back > 0 ? (mine[back].at, mine[back].used) : (from, 0.0)
        guard lasts > 0, let base = begun.0 > t - span ? begun : mine.last(where: { $0.at <= t - span }).map({ ($0.at, $0.used) }), t - base.0 >= span / 4 else { return .null }
        let hours = (t - base.0) / 3600, rate = max(0, used - base.1) / hours, open = used < full
        let hit = open && rate > 0 ? t + (full - used) / rate * 3600 : .infinity
        return ["per_hour": .double(rate), "over_h": .double(round1(hours)), "full_at": hit < to ? .double(hit) : .null, "end": .double(min(100, used + rate * (to - t) / 3600))]
    }

    // ---------------------------------------------------------------- the plans
    /// Without a fresh reading the studio starts only a few runs an hour, and the room that `providerState` names is a rule, not a measurement.
    private static func guessed(_ provider: String, _ state: JSON) -> Bool { Accounts.mode(provider) != .key && ["stale", "unavailable"].contains(state["label"].s) }

    /// `plans`: each account with its windows, `tight` being the one that decides. `next`: whether work can start, with whom, or else when, and whether a `full` window is why.
    /// `unread`: the pools that nobody can read or that are not in use.
    public static func report() throws -> JSON {
        let t = now(), on = Set(Providers.names())
        var unread: [JSON] = [], open: [JSON] = [], waits: [JSON] = []
        let plans = try Quota.groups.map { (name, provider, pools) -> JSON in
            let state = try Quota.providerState(provider), key = Accounts.mode(provider) == .key, own = Config.get("providers.\(provider).pool").s
            var windows: [JSON] = [], plan = ""
            for pool in key ? [] : pools {
                let last = try Quota.latest(pool)
                if last.isEmpty { if Quota.pool(pool)?["provider"].str == nil { unread.append(J(pool)) } }
                for (win, row) in last.sorted(by: { (Quota.length($0.key) ?? 0, $0.key) < (Quota.length($1.key) ?? 0, $1.key) }) {
                    let e = try Quota.effective(row), ends = e["resets_at"].dbl, lasts = Quota.length(win) ?? 0, meta: JSON = ["id": J("\(pool):\(win)"), "own": .bool(pool == own), "label": e["label"], "read_at": row["ts"], "pool": J(pool)]
                    if !row["plan"].s.isEmpty { plan = row["plan"].s }
                    // Without a coming reset there is no window to draw: it ended, or somebody typed the number in.
                    let whole = ends > t && lasts > 0
                    let readings = whole ? try DB.q("SELECT ts, used_pct, resets_at FROM quota WHERE pool=? AND win=? AND ts>=? ORDER BY ts, id", pool, win, ends - lasts - 600) : []
                    let runs = whole ? try DB.q("SELECT s.started, s.ended, s.work_id, s.project, w.title FROM spans s LEFT JOIN work w ON w.id=s.work_id WHERE s.kind='agent' AND s.provider=? "
                        + "AND s.started<? AND COALESCE(s.ended, CASE WHEN s.started>? THEN ? ELSE s.started END)>? ORDER BY s.started", provider, t, t - 7200, t, ends - lasts) : []
                    let drawn = window(win, used: e["used_pct"].dbl, resets: whole ? ends : 0, kept: Quota.reserve(win), readings: readings, runs: runs, at: t)
                    windows.append(Config.merge(whole ? drawn : ["win": J(win), "name": drawn["name"], "used": drawn["used"], "kept": drawn["kept"], "points": []], meta))
                }
            }
            func room(_ w: JSON) -> Double { 100 - w["used"].dbl - w["kept"].dbl }
            // Only the pool that the provider runs on decides: the chat of ChatGPT has a limit of its own.
            let mine = windows.filter { $0["own"].truthy }, full = mine.filter { room($0) <= 0 }, tight = full.max { $0["to"].dbl < $1["to"].dbl } ?? mine.min { room($0) < room($1) }
            let eligible = state["eligible"].truthy, opens = eligible ? 0 : full.map { $0["to"].dbl }.max() ?? 0, until = max(state["until"].dbl, opens), unread = guessed(provider, state)
            if on.contains(provider) {
                if eligible { open.append(["provider": J(provider), "name": J(name), "room": state["headroom"], "unread": .bool(unread)]) }
                else if until > t { waits.append(["provider": J(provider), "name": J(name), "at": .double(until), "win": tight?["win"] ?? "", "full": .bool(opens >= until), "reason": state["reason"]]) }
            }
            return ["name": J(name), "provider": J(provider), "plan": J(plan), "key": .bool(key), "on": .bool(on.contains(provider)), "can_start": state["eligible"], "reason": state["reason"], "room": state["headroom"],
                    "until": until > t ? .double(until) : .null, "unread": .bool(unread), "tight": tight?["id"] ?? "", "windows": .array(windows)]
        }
        // The others have no curve here, but they can take work.
        for provider in on.subtracting(Quota.groups.map(\.1)).sorted() {
            let state = try Quota.providerState(provider)
            if state["eligible"].truthy { open.append(["provider": J(provider), "name": J(Connections.title(provider).name), "room": state["headroom"], "unread": .bool(guessed(provider, state))]) }
        }
        var next: JSON = ["now": false, "waiting": J(try DB.one("SELECT COUNT(*) n FROM work WHERE state='waiting_quota'")?["n"].int ?? 0)]
        if let best = open.max(by: { ($0["unread"].truthy ? 0 : 1, $0["room"].dbl) < ($1["unread"].truthy ? 0 : 1, $1["room"].dbl) }) {
            next = Config.merge(next, Config.merge(best, ["now": true, "open": .array(open.map { $0["name"] })]))
        } else if let first = waits.min(by: { $0["at"].dbl < $1["at"].dbl }) { next = Config.merge(next, first) }
        return ["plans": .array(plans), "next": next, "unread": .array(unread)]
    }

    // ---------------------------------------------------------------- where it went
    /// Fresh tokens (cached reads are not counted, as in the budgets) of the studio's agent runs of the last `days` calendar days, by day and by
    /// app, and in each app by work item and step. With `day`, a beginning of a day, the apps are those of that day; the days stay as they are.
    public static func spent(days: Int = 7, day: Double? = nil) throws -> JSON {
        let cal = Calendar.current, today = cal.startOfDay(for: Date(timeIntervalSince1970: now()))
        let starts = (0..<max(1, days)).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today)?.timeIntervalSince1970 }
        let rows = try DB.q("SELECT s.work_id, s.project, s.name, s.ok, s.ended, s.started, s.dur_s, s.input, s.cached, s.output, s.cost_usd, w.title, w.state FROM spans s "
            + "LEFT JOIN work w ON w.id=s.work_id WHERE s.kind='agent' AND s.started>=? ORDER BY s.started", starts.first ?? 0)
        func fresh(_ r: JSON) -> Int { r["input"].int + r["output"].int }
        func start(_ r: JSON) -> Double { starts.last { $0 <= r["started"].dbl } ?? 0 }
        func sums(_ rows: [JSON]) -> JSON {
            ["tokens": J(rows.reduce(0) { $0 + fresh($1) }), "cached": J(rows.reduce(0) { $0 + $1["cached"].int }), "runs": J(rows.count), "secs": .double(rows.reduce(0) { $0 + $1["dur_s"].dbl }),
             "failed": J(rows.filter { !$0["ended"].isNull && !$0["ok"].truthy }.count), "cost": .double((rows.reduce(0) { $0 + $1["cost_usd"].dbl } * 100).rounded() / 100)]
        }
        /// The groups of `rows` by a text of theirs, the biggest first.
        func groups(_ rows: [JSON], _ key: (JSON) -> String, _ more: (String, [JSON]) -> JSON) -> JSON {
            .array(Dictionary(grouping: rows, by: key).map { k, r in (r.reduce(0) { $0 + fresh($1) }, k, Config.merge(sums(r), more(k, r))) }.sorted { ($0.0, $1.1) > ($1.0, $0.1) }.map(\.2))
        }
        let perDay = Dictionary(grouping: rows, by: start)
        let shown = day.map { perDay[$0] ?? [] } ?? rows
        let apps = groups(shown, { $0["project"].s }) { app, r in
            ["app": J(app), "items": groups(r, { "\($0["work_id"].int)" }) { id, r in
                ["work": J(Int(id) ?? 0), "title": r[0]["title"], "state": r[0]["state"], "last": r.last?["started"] ?? .null,
                 "steps": groups(r, { String($0["name"].s.split(separator: ":").first ?? "") }) { step, _ in ["step": J(step)] }]
            }]
        }
        return Config.merge(sums(shown), ["apps": apps, "days": .array(starts.map { d in
            ["at": .double(d), "tokens": J((perDay[d] ?? []).reduce(0) { $0 + fresh($1) }),
             "apps": J(Dictionary(grouping: perDay[d] ?? [], by: { $0["project"].s }).mapValues { $0.reduce(0) { $0 + fresh($1) } })]
        })])
    }
}
