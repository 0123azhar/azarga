// Usage monitoring per quota pool, reading labels, and the scheduling policy built on them.
//
// Pools and what shares them:
// - claude_sub: all Claude surfaces (claude.ai, Claude Code, Claude Desktop) share one limit. Windows: five_hour, seven_day.
// - codex_sub: ChatGPT Work and Codex share usage; local messages and cloud tasks share the allowance.
// - chatgpt_chat: ChatGPT chat model caps. No supported automated read path.
// - *_api: pay-as-you-go API. Separately billed, off until authorized.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Quota {
    private static let lock = NSLock()
    private static var table: [(String, JSON)] = [
        ("claude_sub", ["provider": "claude", "billing": "subscription", "auto": true,
                        "members": "Claude desktop, web and mobile chat; Claude Code (CLI, VS Code, headless); Cowork",
                        "check": "claude.ai > Settings > Usage, or /usage in Claude Code"]),
        ("codex_sub", ["provider": "codex", "billing": "subscription", "auto": true,
                       "members": "Codex CLI, IDE extension, cloud tasks, code review; ChatGPT Work",
                       "check": "chatgpt.com/codex/settings/usage, or /status in Codex"]),
        ("chatgpt_chat", ["provider": nil, "billing": "subscription", "auto": false,
                          "members": "ChatGPT desktop, web and mobile chat (per-model message caps)",
                          "check": "ChatGPT app: the model picker shows the cap and reset time once a cap is hit; there is no usage page"]),
        ("claude_api", ["provider": nil, "billing": "api", "auto": false, "members": "Anthropic API keys (not used)",
                        "check": "platform.claude.com > Usage"]),
        ("openai_api", ["provider": nil, "billing": "api", "auto": false, "members": "OpenAI API keys (not used)",
                        "check": "platform.openai.com > Usage"]),
    ]
    static let windows = [300: "five_hour", 10080: "seven_day"]
    /// Older readings of a window go when a new one comes: the open app stores one every five minutes. Those of a longer window stay as long as it lasts.
    static let keepDays = 7.0

    public static var pools: [(String, JSON)] {
        lock.lock()
        defer { lock.unlock() }
        return table
    }

    public static func pool(_ name: String) -> JSON? { pools.first { $0.0 == name }?.1 }

    static func addPool(_ name: String, _ meta: JSON) {
        lock.lock()
        defer { lock.unlock() }
        if !table.contains(where: { $0.0 == name }) { table.append((name, meta)) }
    }

    public static func record(_ pool: String, _ win: String, _ usedPct: Double, _ resetsAt: Double?, _ label: String, _ source: String,
                              plan: String = "", detail: JSON = [:]) throws {
        let prev = try latest(pool)[win]
        try DB.x("INSERT INTO quota(ts,pool,win,used_pct,resets_at,label,source,plan,detail) VALUES(?,?,?,?,?,?,?,?,?)",
                 now(), pool, win, usedPct, resetsAt, label, source, plan, detail.dump())
        try DB.x("DELETE FROM quota WHERE pool=? AND win=? AND ts<?", pool, win, now() - max(keepDays * 86400, length(win) ?? 0))
        if label == "provider-reported", let prev = prev, prev["label"].s == "provider-reported", prev["resets_at"].dbl != 0,
           let ra = resetsAt, ra != 0, abs(prev["resets_at"].dbl - ra) < 120, usedPct > prev["used_pct"].dbl {
            let tokens = try localTokens(self.pool(pool)?["provider"].str, since: prev["ts"].dbl)
            if tokens > 0 {                                  // learn % per 1k tokens to estimate between readings
                let new = (usedPct - prev["used_pct"].dbl) / (Double(tokens) / 1000), key = "\(pool):\(win)"
                try DB.kvChange("quota_factor") { f in
                    let v = f[key].optDbl.map { 0.5 * $0 + 0.5 * new } ?? new
                    f[key] = .double((v * 1e6).rounded() / 1e6)
                }
            }
        }
    }

    /// The provider's complete answer names these windows. One that it has not named for half an hour (`quota_stale_s`) is gone, as after a
    /// change of plan. Its last reading would stay on the Usage page and go on deciding whether work may start.
    static func reported(_ pool: String, _ wins: [String]) throws {
        guard !wins.isEmpty else { return }
        try DB.x("DELETE FROM quota WHERE pool=? AND ts<? AND win NOT IN (\(wins.map { _ in "?" }.joined(separator: ",")))",
                 args: [pool, now() - Config.get("quota_stale_s").dbl] + wins)
    }

    /// How long a window lasts, in seconds; nil when its name does not say. Codex's other windows are named by their minutes ("43200m").
    public static func length(_ win: String) -> Double? {
        let minutes = windows.first { win.hasPrefix($0.value) }?.key ?? (win.hasSuffix("m") ? Int(win.dropLast()) : nil)
        return minutes.map { Double($0) * 60 }
    }

    /// A window in plain words: "5-hour limit", "weekly limit", "30-day limit".
    public static func windowName(_ win: String) -> String {
        if let known = ["five_hour": "5-hour limit", "seven_day": "weekly limit", "month": "monthly limit", "-": ""][win] { return known }
        guard win.hasSuffix("m"), let seconds = length(win) else { return win.replacingOccurrences(of: "_", with: " ") }
        let (n, unit) = seconds >= 86400 ? (seconds / 86400, "day") : seconds >= 3600 ? (seconds / 3600, "hour") : (seconds / 60, "minute")
        return "\(Int(n.rounded()))-\(unit) limit"
    }

    /// The part of a window that is kept for the owner, in %. The setting names two windows. One that is named by its minutes gets the weekly
    /// part when it lasts a day or longer, else the five-hour part: a plan with a single limit for 30 days would otherwise have none.
    static func reserve(_ win: String) -> Double {
        let set = Config.get("reserve")
        if let own = set[win].optDbl { return own }
        return reserveKey(win).map { set[$0].dbl } ?? 0
    }

    /// The setting that decides about a window; nil for one that has none, as the month of an API key, which has its own limit.
    public static func reserveKey(_ win: String) -> String? {
        if ["five_hour", "seven_day"].contains(win) { return win }
        guard win.hasSuffix("m"), let seconds = length(win) else { return nil }
        return seconds < 86400 ? "five_hour" : "seven_day"
    }

    /// Keep another part for the owner, and let waiting work look again. Returns how many items did.
    @discardableResult
    public static func setReserve(_ win: String, _ pct: Double) throws -> Int {
        guard let key = reserveKey(win), (0...50).contains(pct) else { throw StudioError.value("win must be five_hour or seven_day, pct 0-50") }
        try Config.set("reserve.\(key)", .double(pct))
        try DB.audit("quota.reserve", actor: "owner", ["win": J(key), "pct": .double(pct)])
        return try releaseWaits()
    }

    public static func latest(_ pool: String) throws -> [String: JSON] {
        var out: [String: JSON] = [:]
        for r in try DB.q("SELECT * FROM quota WHERE id IN (SELECT MAX(id) FROM quota WHERE pool=? GROUP BY win)", pool) { out[r["win"].s] = r }
        return out
    }

    static func localTokens(_ provider: String?, since: Double) throws -> Int {
        guard let provider = provider else { return 0 }
        return try DB.q("SELECT tokens FROM steps WHERE provider=? AND ended>?", provider, since).reduce(0) {
            let t = JSON.parse($1["tokens"].str) ?? [:]
            return $0 + t["input"].int + t["output"].int
        }
    }

    /// What a stored reading means now: effective used %, display label and a note.
    public static func effective(_ row: JSON) throws -> JSON {
        let t = now(), staleS = Config.get("quota_stale_s").dbl
        var used = row["used_pct"].dbl, label = row["label"].s, note = ""
        let factor = try DB.kvGet("quota_factor")["\(row["pool"].s):\(row["win"].s)"].optDbl
        let provider = pool(row["pool"].s)?["provider"].str
        let usable = factor != nil && factor != 0 && provider != nil
        let lasts = length(row["win"].s) ?? .infinity
        // A number that the owner typed in may come without a reset time: it cannot hold for longer than its window lasts.
        let ended = (row["resets_at"].dbl != 0 ? row["resets_at"].dbl : row["ts"].dbl + lasts) <= t
        if ended {
            // At most one window's worth: without a newer reading, all tokens since a reset long past would count until nothing may start.
            let since = max(row["resets_at"].dbl, t - lasts)
            used = usable ? min(100.0, Double(try localTokens(provider, since: since)) / 1000 * factor!) : 0.0
            label = "estimated"
            note = "window reset since the last reading"
        } else if t - row["ts"].dbl > staleS {
            if usable {
                used = min(100.0, used + Double(try localTokens(provider, since: row["ts"].dbl)) / 1000 * factor!)
                label = "estimated"
                note = "last \(row["label"].s) reading plus local activity"
            } else {
                note = "last \(row["label"].s) reading"
                label = "stale"
            }
        }
        return ["used_pct": .double(round1(used)), "label": J(label), "note": J(note), "resets_at": ended ? .null : row["resets_at"],
                "age_s": J(t - row["ts"].dbl)]
    }

    // ---------------------------------------------------------------- readers

    /// Test hook: replaces `codexRpc`.
    static var rpc: ([(String, JSON?)], Double) -> [JSON?] = { codexRpc($0, timeout: $1) }

    /// Run JSON-RPC calls against `codex app-server` (stdio JSONL). Returns results in order, nil for failures.
    static func codexRpc(_ calls: [(String, JSON?)], timeout: Double = 25) -> [JSON?] {
        let bin = Config.findBin("codex")
        guard !bin.isEmpty, let p = LineProc([bin, "app-server"]) else { return calls.map { _ in nil } }
        defer {
            p.terminate()
            _ = p.wait(timeout: 5)
        }
        func recv(_ want: Int) -> JSON? {
            let end = now() + timeout
            while now() < end {
                switch p.next(timeout: 1) {
                case .eof: return nil
                case .timeout: continue
                case .line(let l):
                    if let m = JSON.parse(l), m["id"].optInt == want, case .int = m["id"] { return m["result"] }
                }
            }
            return nil
        }
        let hello: JSON = ["id": 0, "method": "initialize", "params": ["clientInfo": ["name": "studio", "title": "studio", "version": "0.2"]]]
        p.write(hello.dump() + "\n")
        guard recv(0) != nil else { return calls.map { _ in nil } }
        p.write("{\"method\":\"initialized\"}\n")
        var out: [JSON?] = []
        for (i, c) in calls.enumerated() {
            var m: JSON = ["id": .int(i + 1), "method": .string(c.0)]
            if let params = c.1 { m["params"] = params }
            p.write(m.dump() + "\n")
            out.append(recv(i + 1))
        }
        return out
    }

    /// Provider-reported Codex limits through the app-server `account/rateLimits/read` method.
    @discardableResult
    public static func readCodex() throws -> JSON? {
        let res = rpc([("account/read", [:]), ("account/rateLimits/read", nil)], 25)
        let acct = res[0] ?? .null, rl = res[1] ?? .null
        var snap = rl["rateLimits"]
        guard snap.truthy else { return nil }
        let plan = firstNonEmpty(snap["planType"].s, acct["account"]["planType"].s)
        var named: [String] = []
        for key in ["primary", "secondary"] {
            let w = snap[key]
            guard w.truthy else { continue }
            let mins = w["windowDurationMins"].int
            named.append(windows[mins] ?? "\(mins)m")
            try record("codex_sub", named.last!, w["usedPercent"].dbl, w["resetsAt"].optDbl, "provider-reported",
                       "codex app-server account/rateLimits/read", plan: plan,
                       detail: ["reached": snap["rateLimitReachedType"], "credits": snap["credits"]["hasCredits"],
                                "reset_credits": rl["rateLimitResetCredits"]["availableCount"]])
        }
        try reported("codex_sub", named)
        if snap["rateLimitReachedType"].truthy || rl["ordinaryUsageAllowed"] == .bool(false) {
            let wins = [snap["primary"], snap["secondary"]].filter { $0.truthy }
            let full = wins.filter { $0["usedPercent"].dbl >= 100 }
            let until = (full.isEmpty ? wins : full).map { $0["resetsAt"].dbl }.max() ?? 0     // the window that is actually exhausted
            try markThrottled("codex", until == 0 ? nil : until, "account/rateLimits/read: \(firstNonEmpty(snap["rateLimitReachedType"].s, "usage not allowed"))", plan: true)
            snap["throttled_until"] = .double(until == 0 ? now() + 900 : until)
        }
        return snap
    }

    /// Store the `rate_limit_event` a headless Claude Code run emits. Returns true when the run was throttled.
    public static func ingestClaude(_ info: JSON?, plan: String = "pro") throws -> Bool {
        guard let info = info, info.truthy else { return false }
        var wins = info["unifiedWindows"].obj
        if wins.isEmpty, let t = info["rateLimitType"].str, !t.isEmpty, !info["utilization"].isNull {
            wins = [t: ["utilization": info["utilization"], "resetsAt": info["resetsAt"], "status": info["status"]]]
        }
        for (win, w) in wins {
            try record("claude_sub", win, round1(w["utilization"].dbl * 100), w["resetsAt"].optDbl, "provider-reported",
                       "claude -p stream-json rate_limit_event", plan: plan,
                       detail: ["status": w["status"], "overage": info["overageStatus"], "using_overage": info["isUsingOverage"]])
        }
        if info["isUsingOverage"].truthy {                  // separately billed usage credits: stop and tell the owner
            try markThrottled("claude", info["overageResetsAt"].optDbl ?? now() + 3600, "usage credits in use (separately billed)")
            try DB.audit("quota.billing_alert", ["provider": "claude", "detail": "isUsingOverage reported"])
            return true
        }
        if info["status"].s == "rejected" {
            try markThrottled("claude", info["resetsAt"].optDbl, "rate_limit_event rejected")
            return true
        }
        return false
    }

    /// What `refresh` answered, for the owner: "Claude read from Keychain, Codex not read (fallback off)".
    public static func said(_ r: JSON) -> String {
        let say = ["keychain": "read from Keychain", "fallback": "fallback", "asked": "needs your choice", "off": "not read (fallback off)", "failed": "unavailable", "skipped": "not read"]
        return "Claude \(say[r["claude"].s] ?? "?"), Codex \(say[r["codex"].s] ?? "?")"
    }

    /// Refresh provider-reported readings. First the free direct read (`DirectUsage`: Keychain login > usage endpoint);
    /// when it fails, the owner's `usage_fallback.<provider>`: always | never | ask (the app pops up the question).
    /// Per provider the result is keychain | fallback | asked | off | failed | skipped.
    @discardableResult
    public static func refresh(force: Bool = false) throws -> JSON {
        var out: JSON = [:]
        for p in ["claude", "codex"] {
            let r = DirectUsage.read(p, auto: !force)
            if r.why == nil {
                try clearAsk(p)
                out[p] = "keychain"
            } else {
                out[p] = J(try fallback(p, r.why!, force: force))
            }
        }
        return out
    }

    /// Reading after a Codex run: direct first; the app-server only when the owner chose to always fall back.
    static func codexAfterRun() throws -> JSON? {
        let r = DirectUsage.read("codex", auto: true)
        if r.why == nil { return r.snap }
        guard try fallback("codex", r.why!, force: false) == "fallback" else { return nil }
        return try readCodex()
    }

    public static let fallbackModes = ["ask", "always", "never"]
    public static func fallbackMode(_ p: String) -> String {
        let m = Config.get("usage_fallback.\(p)").s
        return fallbackModes.contains(m) ? m : "ask"
    }
    static func fallbackName(_ p: String) -> String {
        p == "claude" ? "a tiny Claude run (~1.5k tokens)" : "the local Codex app-server (no tokens)"
    }

    static func fallback(_ p: String, _ why: String, force: Bool) throws -> String {
        switch fallbackMode(p) {
        case "never": return "off"
        case "always": return try runFallback(p, force: force)
        default:
            let snoozed = try DB.kvGet("usage_ask_snooze")[p].dbl > now()
            if force || !snoozed {
                try DB.kvChange("usage_ask") { $0[p] = ["why": J(why), "ts": .double(now()), "fallback": J(fallbackName(p))] }
            }
            return "asked"
        }
    }

    /// Claude's fallback is a paid probe, so unforced calls stay gated by staleness and `claude_probe_min_s`.
    static func runFallback(_ p: String, force: Bool) throws -> String {
        if p == "codex" { return try readCodex() != nil ? "fallback" : "failed" }
        let age = try latest("claude_sub").values.map { now() - $0["ts"].dbl }.min() ?? 1e12
        let lastProbe = try DB.kvGet("claude_probe_ts").dbl
        guard force || (age > Config.get("quota_stale_s").dbl && now() - lastProbe > Config.get("claude_probe_min_s").dbl) else { return "skipped" }
        try DB.kvSet("claude_probe_ts", .double(now()))
        return try Providers.claudeProbe() ? "fallback" : "failed"
    }

    static func clearAsk(_ p: String) throws {
        guard try !DB.kvGet("usage_ask")[p].isNull else { return }        // read on every refresh; nothing to clear takes no write lock
        try DB.kvChange("usage_ask") { $0 = .object($0.obj.filter { $0.key != p }) }
    }

    /// Pending fallback questions for the app popup: provider -> why, ts, fallback.
    public static func pendingAsks() -> JSON { (try? DB.kvGet("usage_ask")) ?? [:] }

    /// The owner's answer to the popup (or a setting change). choice: once | always | never | ask | later.
    @discardableResult
    public static func answerFallback(_ p: String, _ choice: String) throws -> JSON {
        guard ["claude", "codex"].contains(p), ["once", "always", "never", "ask", "later"].contains(choice) else {
            throw StudioError.value("provider must be claude or codex; choice once|always|never|ask|later")
        }
        if ["always", "never", "ask"].contains(choice) { try Config.set("usage_fallback.\(p)", J(choice)) }     // first: not saved, it is asked again
        try clearAsk(p)
        try DB.audit("quota.fallback", actor: "owner", ["provider": J(p), "choice": J(choice)])
        if choice == "later" {
            try DB.kvChange("usage_ask_snooze") { $0[p] = .double(now() + Config.get("usage_ask_snooze_s").dbl) }
        }
        guard ["once", "always"].contains(choice) else {
            return ["ok": true, "message": J("\(p == "claude" ? "Claude" : "Codex") fallback: \(choice == "later" ? "asked again later" : choice)")]
        }
        let r = try runFallback(p, force: true)
        _ = try releaseWaits()
        return ["ok": .bool(r == "fallback"), "message": J("\(p == "claude" ? "Claude" : "Codex") usage via \(fallbackName(p)): \(r == "fallback" ? "ok" : "unavailable")")]
    }

    private static let autoLock = NSLock()
    private static var autoBusy = false

    /// Non-blocking periodic refresh for the app poll and scheduler ticks, at most every `usage_refresh_s`;
    /// a paid Claude fallback stays gated by `claude_probe_min_s`. Overlapping calls are dropped.
    public static func autoRefresh() {
        autoLock.lock()
        let last = (try? DB.kvGet("usage_refresh_ts").dbl) ?? 0
        let paused = (try? DB.kvGet("paused_all").truthy) ?? false   // master pause: no background token spend either
        guard !paused, !autoBusy, now() - last >= Config.get("usage_refresh_s").dbl else { autoLock.unlock(); return }
        autoBusy = true
        autoLock.unlock()
        let t = Thread {
            defer { autoLock.lock(); autoBusy = false; autoLock.unlock() }
            try? DB.kvSet("usage_refresh_ts", .double(now()))
            _ = try? refresh()
            _ = try? releaseIfFree()
        }
        t.name = "studio-usage-refresh"
        t.start()
    }

    public static func setManual(_ pool: String, _ win: String, _ usedPct: Double, resetsAt: Double? = nil) throws {
        guard self.pool(pool) != nil else {
            throw StudioError.value("unknown pool \(pool); known: \(pools.map { $0.0 }.joined(separator: ", "))")
        }
        guard try length(win) != nil || latest(pool)[win] != nil else { throw StudioError.value("unknown window \(win); use five_hour or seven_day") }
        // a stored inf or 1e300 (`quota-set`, the owner tools) would trap every later status read in Int(…)
        guard (0...100).contains(usedPct) else { throw StudioError.value("used_pct must be between 0 and 100") }
        guard resetsAt.map((0...4e9).contains) ?? true else { throw StudioError.value("resets_at must be a time in seconds since 1970") }
        try record(pool, win, usedPct, resetsAt, "manual", "entered by owner")
        try DB.audit("quota.manual", actor: "owner", ["pool": J(pool), "win": J(win), "used_pct": J(usedPct), "resets_at": J(resetsAt)])
    }

    /// A limit belongs to what pays: the plan's does not stop runs on an API key, and the key's not those on the plan.
    private static func payer(_ provider: String, _ plan: Bool) -> String { !plan && Accounts.mode(provider) == .key ? "\(provider) key" : provider }

    /// `plan`: the plan's own reading says so. Else it is what the provider's runs are paid by now.
    public static func markThrottled(_ provider: String, _ resetsAt: Double?, _ source: String, plan: Bool = false) throws {
        let t = now(), reported = resetsAt ?? 0
        let known = reported > t
        let until = known ? reported : t + 900                  // missing or expired reset: bounded 15 minute backoff
        try DB.kvChange("throttle") { $0[payer(provider, plan)] = ["until": .double(until), "source": J(source), "ts": .double(t), "known_reset": .bool(known)] }
        try DB.audit("quota.throttled", ["provider": J(provider), "until": .double(until), "source": J(source)])
    }

    public static func throttledUntil(_ provider: String, plan: Bool = false) throws -> Double { try DB.kvGet("throttle")[payer(provider, plan)]["until"].dbl }

    /// Can the scheduler start a run on this provider now? Returns eligible, reason, until, headroom, label.
    public static func providerState(_ provider: String) throws -> JSON {
        let cfg = Config.get("providers.\(provider)")
        if cfg["billing"].s == "api", !Config.get("paid_api.authorized").truthy {
            return ["eligible": false, "reason": "paid API use is not authorized", "until": nil, "headroom": 0, "label": "n/a"]
        }
        let until = try throttledUntil(provider)
        if until > now() { return ["eligible": false, "reason": "throttled", "until": .double(until), "headroom": 0, "label": "provider-reported"] }
        if Accounts.mode(provider) == .key { return Accounts.state(provider) }
        let rows = try latest(cfg["pool"].s)
        var head = 100.0, labels = Set<String>()
        for (win, r) in rows.sorted(by: { $0.key < $1.key }) {
            let e = try effective(r)
            labels.insert(e["label"].s)
            let kept = reserve(win), h = 100 - e["used_pct"].dbl - kept
            if h <= 0 {
                func pct(_ v: Double) -> String { String(format: "%g%%", v) }
                let why = kept > 0 ? "is inside the \(pct(kept)) reserve (\(pct(e["used_pct"].dbl)) used" : "is used up (\(pct(e["used_pct"].dbl))"
                return ["eligible": false, "reason": "\(windowName(win)) \(why), \(e["label"]))", "until": e["resets_at"], "headroom": 0, "label": e["label"]]
            }
            head = min(head, h)
        }
        if rows.isEmpty || labels.isSubset(of: ["stale"]) {
            let recent = try DB.one("SELECT COUNT(*) n FROM steps WHERE provider=? AND started>?", provider, now() - 3600)!["n"].int
            let cap = Config.get("unknown_quota_runs_per_hour").int, lab = rows.isEmpty ? "unavailable" : "stale"
            if recent >= cap {
                return ["eligible": false, "reason": J("quota reading \(lab): capped at \(cap) runs per hour"), "until": .double(now() + 900),
                        "headroom": 0, "label": J(lab)]
            }
            return ["eligible": true, "reason": "no fresh reading: bounded mode", "until": nil, "headroom": 10.0, "label": J(lab)]
        }
        return ["eligible": true, "reason": "ok", "until": nil, "headroom": .double(round1(head)), "label": J(labels.sorted().joined(separator: "/"))]
    }

    /// Usage split by account: Claude (Anthropic) and ChatGPT (OpenAI: Codex, chat, API), each with whether new work can start.
    public static let groups: [(String, String, [String])] = [("Claude", "claude", ["claude_sub", "claude_api"]),
                                                              ("ChatGPT", "codex", ["codex_sub", "chatgpt_chat", "openai_api"])]

    public static func grouped(_ row: (JSON) -> JSON) throws -> [JSON] {
        let rows = try report()
        return try groups.map { (name, provider, pools) in
            let st = try providerState(provider)
            return ["name": J(name), "provider": J(provider), "can_start": st["eligible"], "reason": st["reason"], "headroom": st["headroom"],
                    "keychain": DirectUsage.status()[provider], "fallback": J(fallbackMode(provider)),
                    "rows": .array((Accounts.mode(provider) == .key ? [Accounts.row(provider)] : rows.filter { pools.contains($0["pool"].s) }).map(row))]
        }
    }

    /// For a waiting_quota work row: "until Sun 19:00 (or sooner if usage frees up): <why>"; "" for other states.
    public static func waitText(_ w: JSON) -> String {
        guard w["state"].s == "waiting_quota" else { return "" }
        let nb = w["not_before"].dbl
        let when = nb > now() ? "until \(AppState.when(nb))" : "re-checking now"
        return "\(when): \(firstNonEmpty(w["blocker"].s, "no provider has quota").cut(240))"
    }

    /// Clear quota waits so the scheduler re-checks every waiting item now. Returns how many were released.
    @discardableResult
    public static func releaseWaits(_ why: String = "owner change") throws -> Int {
        let n = try DB.one("SELECT COUNT(*) n FROM work WHERE state='waiting_quota' AND not_before>?", now())!["n"].int
        try DB.x("UPDATE work SET not_before=0 WHERE state='waiting_quota'")
        if n > 0 { try DB.audit("quota.released", ["n": .int(n), "why": J(why)]) }
        return n
    }

    /// The providers with room, and those of them whose room lifts the waits at the next usage refresh. Claude and Codex count every
    /// time, because their limit may have come and gone since the last one. Another provider often has no reading and then always seems to
    /// have room. It counts when it had none at the last refresh, or was not there: work that it may not take would only start and wait again.
    static func room() throws -> (all: [String], lifts: [String]) {
        let before = try DB.kvGet("quota_room").strings, all = try Providers.names().filter { try providerState($0)["eligible"].truthy }
        return (all, all.filter { ["claude", "codex"].contains($0) || !before.contains($0) })
    }

    /// When no provider can start a run now: the first time one can, and why each waits. nil while one can.
    static func allWait() throws -> String? {
        let states = try Providers.names().map { ($0, try providerState($0)) }
        guard !states.contains(where: { $0.1["eligible"].truthy }), let first = states.map({ $0.1["until"].dbl }).filter({ $0 > now() }).min() else { return nil }
        return "\(AppState.when(first)) (" + states.filter { $0.1["until"].dbl > now() }.map { "\($0.0): \($0.1["reason"].s)" }.joined(separator: "; ") + ")"
    }

    /// After a usage refresh: when a provider has room again, lift the waits early ("or sooner if usage frees up").
    @discardableResult
    static func releaseIfFree() throws -> Int {
        let (all, lifts) = try room()
        try DB.kvSet("quota_room", J(all))
        return lifts.isEmpty ? 0 : try releaseWaits("usage freed up: " + lifts.joined(separator: ", "))
    }

    /// Rows for `studio usage`: one per pool window, labelled by how the number was obtained.
    public static func report() throws -> [JSON] {
        var rows: [JSON] = []
        for (pool, meta) in pools {
            let cur = try latest(pool)
            let thr = meta["provider"].str != nil ? try throttledUntil(meta["provider"].s, plan: true) : 0
            if cur.isEmpty {
                rows.append(["pool": J(pool), "win": "-", "plan": "", "used_pct": nil, "remaining_pct": nil, "resets_at": nil,
                             "throttle": thr > now() ? "throttled" : "-", "label": "unavailable", "source": J("check: " + meta["check"].s),
                             "age_s": nil, "members": meta["members"], "billing": meta["billing"]])
                continue
            }
            for (win, r) in cur.sorted(by: { $0.key < $1.key }) {
                let e = try effective(r)
                rows.append(["pool": J(pool), "win": J(win), "plan": r["plan"], "used_pct": e["used_pct"],
                             "remaining_pct": .double(round1(100 - e["used_pct"].dbl)), "resets_at": e["resets_at"],
                             "throttle": thr > now() ? "throttled" : "ok", "label": e["label"],
                             "source": J(r["source"].s + (e["note"].s.isEmpty ? "" : " (\(e["note"].s))")), "age_s": e["age_s"],
                             "members": meta["members"], "billing": meta["billing"]])
            }
        }
        return rows
    }
}
