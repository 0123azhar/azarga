// How much of the owner's plans is used, asked of the agents' own command lines: `claude -p /usage`, and the app-server of Codex. Neither costs tokens.
// The studio opens no sign-in, holds no token and sends nothing itself: each command line uses the sign-in that it keeps, as when its owner types the
// question. Between two readings each run of Claude Code reports its limits as well (`Quota.ingestClaude`).
@_spi(Internal) import SwilChainCore
import Foundation

public enum PlanUsage {
    /// As its owner would type it, with no session to keep, no tool, no settings and no server started. The small model answers only where a version of
    /// Claude Code from before this command takes it for a prompt, and that version is not asked again.
    static let question = ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--strict-mcp-config", "--setting-sources", "", "--tools", "", "--model", "haiku"]

    /// {provider: {ts, read, old, plan}}: when each plan was last read and what came of it ("ok" or why not).
    static func status() -> JSON { (try? DB.kvGet("usage_read")) ?? [:] }

    /// Why there is no plan to ask about; nil when there is one.
    static func off(_ provider: String) -> String? {
        if !Components.isOn("plan_usage") { return "switched off on the Components page" }
        if Config.get("providers.\(provider).sim").truthy { return "it is simulated here" }
        if !Providers.names().contains(provider) { return "it is switched off" }
        if Accounts.mode(provider) == .key { return "an API key pays for it" }
        return Config.findBin(provider).isEmpty ? "it is not installed" : nil
    }

    /// Why a plan was not read the last time; "" when it was.
    static func why(_ provider: String) -> String {
        let read = status()[provider]["read"].s
        return off(provider) ?? (read == "ok" ? "" : firstNonEmpty(read, "not asked yet"))
    }

    /// How the plan is read and what came of it, for the Usage page.
    static func how(_ provider: String) -> String {
        let why = why(provider), at = status()[provider]["ts"].dbl
        guard off(provider) == nil else { return "not read: \(why)" }
        let way = provider == "claude" ? "Claude Code on this Mac answers /usage" : "Codex on this Mac answers"
        return way + ", without tokens" + (at > 0 ? ". Last asked \(AppState.when(at))" + (why.isEmpty ? "" : ", but: \(why)") : "")
    }

    /// Reads and records one plan. `why` is nil when that worked. `again` also asks a command line that did not know the question.
    /// Codex gives what a run needs to know, too (`Quota.readCodex`).
    static func read(_ provider: String, again: Bool = false) -> (why: String?, snap: JSON?) {
        var why: String?, snap: JSON?
        do {
            if provider == "claude" { why = try claude(again: again) } else {
                snap = try Quota.readCodex()
                if snap == nil { why = "Codex did not say how much of the plan is used. Is it signed in?" }
            }
        } catch { why = "\(error)".cut(160) }
        note(provider) { $0["ts"] = .double(now()); $0["read"] = J(why ?? "ok") }
        return (why, snap)
    }

    static func note(_ provider: String, _ change: (inout JSON) -> Void) {
        _ = try? DB.kvChange("usage_read") { change(&$0[provider]) }
    }

    // ---------------------------------------------------------------- Claude Code

    static let tooOld = "this version of Claude Code does not answer /usage by itself. Update it; until then each run reports the usage"

    private static func claude(again: Bool) throws -> String? {
        let bin = Config.findBin("claude"), version = "\(bin) \(Files.mtime(bin))"
        if !again, status()["claude"]["old"].s == version { return tooOld }
        let r = Accounts.cli(bin, question), answer = JSON.parse(r.out) ?? .null
        let text = firstNonEmpty(answer["result"].s, answer.arr.last?["result"].s ?? "", r.text).trimmed, found = windows(text)
        guard !found.isEmpty else {
            // Tokens were used: it took the question for a prompt.
            let old = answer["total_cost_usd"].dbl > 0 || answer.arr.last?["total_cost_usd"].dbl ?? 0 > 0 || Rx("unknown (skill|slash command|command|option)|isn't available", ci: true).test(text)
            note("claude") { $0["old"] = old ? J(version) : .null }
            if old { return tooOld }
            // What it says without a plan is what this session has cost.
            return Rx("cost: ", ci: true).test(text) ? "Claude Code names no plan. Is it signed in to one?" : firstNonEmpty(text.lines.first?.trimmed.cut(160) ?? "", "Claude Code gave no answer")
        }
        let name = plan(bin), others = Dictionary(found.filter { $0.win.isEmpty }.map { ($0.name, J($0.used)) }) { $1 }, ours = found.filter { !$0.win.isEmpty }
        for w in ours { try Quota.record("claude_sub", w.win, w.used, w.resets, "provider-reported", "claude -p /usage", plan: name, detail: .object(others)) }
        try Quota.reported("claude_sub", ours.map(\.win))
        let full = ours.filter { $0.used >= 100 }
        if !full.isEmpty { try Quota.markThrottled("claude", full.compactMap(\.resets).max(), "/usage: window at 100%", plan: true) }
        return nil
    }

    struct Window: Equatable { let win: String, name: String, used: Double, resets: Double? }

    /// The lines of the answer that name a limit: "Current session: 20% used · 1h 35m of 5h · resets Dec 26 at 3:10pm (Europe/Berlin)".
    /// `win` is empty for the limit of a single model.
    static func windows(_ text: String, at t: Double = now()) -> [Window] {
        let limit = Rx(#"^\s*Current (session|week)(?: \(([^)]*)\))?: (\d+(?:\.\d+)?)% used(?:.*? resets (.+))?$"#, ci: true)
        return text.lines.compactMap { line in
            guard let m = limit.first(line), let used = Double(m[3]) else { return nil }
            let win = m[1].lowercased() == "session" ? "five_hour" : m[2].isEmpty || m[2].lowercased() == "all models" ? "seven_day" : ""
            let lasts = Quota.length(win.isEmpty ? "seven_day" : win) ?? 0
            // A time that lies further ahead than the window lasts was read wrongly: no reset is better than a wrong one, for which work would wait.
            return Window(win: win, name: m[2], used: min(100, round1(used)), resets: time(m[4], after: t).flatMap { $0 - t <= lasts + 7200 ? $0 : nil })
        }
    }

    /// The next moment that these words name: "Dec 26 at 3:10pm (Europe/Berlin)", "3pm", "Dec 30 at 14:00".
    static func time(_ words: String, after t: Double) -> Double? {
        guard let m = Rx(#"^(?:([a-z]{3})[a-z]* (\d{1,2})(?:,? at)?,? )?(\d{1,2})(?::(\d{2}))?(?: ?(am|pm))?(?: \(([^)]+)\))?"#, ci: true).first(words), let hour = Int(m[3]) else { return nil }
        var calendar = Calendar(identifier: .gregorian), at = DateComponents()
        calendar.timeZone = TimeZone(identifier: m[6]) ?? .current
        let half = m[5].lowercased()
        at.hour = half.isEmpty ? hour : hour % 12 + (half == "pm" ? 12 : 0)
        at.minute = Int(m[4]) ?? 0
        if !m[1].isEmpty {
            guard let month = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"].firstIndex(of: m[1].lowercased()) else { return nil }
            at.month = month + 1; at.day = Int(m[2])
        }
        // The minute that it names has perhaps just begun.
        return calendar.nextDate(after: Date(timeIntervalSince1970: t - 60), matching: at, matchingPolicy: .nextTime)?.timeIntervalSince1970
    }

    /// The name of the plan, "max": asked for once a day, because it takes another start of the command line.
    private static func plan(_ bin: String) -> String {
        let last = status()["claude"]["plan"]
        if now() - last["ts"].dbl < 86400 { return last["name"].s }
        let name = JSON.parse(Accounts.cli(bin, ["auth", "status", "--json"]).out)?["subscriptionType"].s ?? ""
        note("claude") { $0["plan"] = ["name": J(name), "ts": .double(now())] }
        return name
    }
}
