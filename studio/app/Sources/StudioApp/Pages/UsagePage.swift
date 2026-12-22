// Usage per provider and window, run health and lessons.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

struct UsagePage: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Usage").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
                Spacer()
                Button {
                    store.act {
                        let r = try Quota.refresh(force: true)
                        _ = try Quota.releaseWaits()
                        let say = ["keychain": "read from Keychain", "fallback": "fallback", "asked": "needs your choice", "off": "not read (fallback off)",
                                   "failed": "unavailable", "skipped": "not read"]
                        return ["ok": true, "message": J("Usage refreshed (Claude \(say[r["claude"].s] ?? "?"), Codex \(say[r["codex"].s] ?? "?"))")]
                    }
                } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Re-read Claude and Codex usage now through your saved logins in the macOS Keychain (no tokens)")
            }
            RunHealth()
            if store.state["usage"].arr.isEmpty { Text("No usage recorded yet.").foregroundStyle(Theme.muted) }
            ForEach(Array(store.state["usage"].arr.enumerated()), id: \.offset) { _, g in
                Card {
                    HStack {
                        Text(g["name"].s).font(.headline).foregroundStyle(Theme.text)
                        Spacer()
                        Text(g["can_start"].truthy ? "can start work" : g["reason"].s).font(.callout)
                            .foregroundStyle(g["can_start"].truthy ? Theme.muted : Theme.bad)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        ForEach(Array(g["rows"].arr.enumerated()), id: \.offset) { _, u in
                            UsageRow(u: u)
                        }
                    }
                    KeychainLine(g: g)
                }
            }
        }
    }
}

/// Run health over the last 7 days: failure rate, retries, provider switches and where the tokens went, per step.
struct RunHealth: View {
    @State private var d: JSON = [:]
    let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    var body: some View {
        Card(component: "tracer") {
            HStack {
                Text("Runs, last 7 days").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: "\(d["works"].int) work items · \(d["failure_rate"].dbl)% steps failed · \(d["retries"].int) step retries · \(d["call_retries"].int) call retries · \(d["provider_switches"].int) provider switches")
                    .font(.callout).foregroundStyle(Theme.muted)
            }
            if d["steps"].arr.isEmpty { Text("No runs recorded yet.").foregroundStyle(Theme.muted) } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow { ForEach(["Step", "Runs", "Failed", "Retries", "Tokens in", "Cached", "Out", "Cost", "Avg time"], id: \.self) { Text($0).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted) } }
                    ForEach(Array(d["steps"].arr.prefix(12).enumerated()), id: \.offset) { _, s in
                        GridRow {
                            Text(s["step"].s).foregroundStyle(Theme.text)
                            Text(verbatim: "\(s["runs"].int)")
                            Text(verbatim: "\(s["failures"].int)").foregroundStyle(s["failures"].int > 0 ? Theme.bad : Theme.text)
                            Text(verbatim: "\(s["retries"].int)").foregroundStyle(s["retries"].int > 0 ? Theme.warn : Theme.text)
                            Text(Self.k(s["input"].int)); Text(Self.k(s["cached"].int)); Text(Self.k(s["output"].int))
                            Text(String(format: "$%.2f", s["cost_usd"].dbl))
                            Text(verbatim: "\(s["avg_s"].int)s").foregroundStyle(Theme.muted)
                        }
                        .font(.callout).monospacedDigit()
                    }
                }
            }
            if !switches.isEmpty {
                Text("Recent provider switches").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).padding(.top, 4)
                ForEach(Array(switches.enumerated()), id: \.offset) { _, x in
                    Text(verbatim: "\(fmtTime(x["ts"].optDbl, "EEE HH:mm")) · \(x["project"].s) #\(x["work"].int) \(x["node"].s): \(x["from"].s) \(x["why"].s) → \(x["to"].s)")
                        .font(.callout).foregroundStyle(Theme.text)
                }
            }
        }
        .onAppear(perform: load).onReceive(timer) { _ in load() }
    }
    @State private var switches: [JSON] = []
    func load() {
        if let n = try? Spans.stats(days: 7) { d = n }
        switches = (try? Spans.recentSwitches(5)) ?? []
    }
    static func k(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? "\(n / 1000)k" : "\(n)" }
}

/// Lessons the studio learned from fixed failures; they are added (within a small budget) to later build, debug and QA prompts.
struct LessonsCard: View {
    @EnvironmentObject var store: Store
    @State private var items: [JSON] = []
    @State private var open = false
    var body: some View {
        Card(component: "lessons") {
            HStack {
                Text("Lessons learned").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: "\(items.count) active").font(.callout).foregroundStyle(Theme.muted)
                if !items.isEmpty { Button(open ? "Hide" : "Show") { open.toggle() }.buttonStyle(.plain).foregroundStyle(Theme.accent) }
            }
            Text("Saved when a check failed and a debug round then fixed it. The most relevant go into later plan, build, debug and QA prompts. Every first-try check result scores the lessons that were used: proven ones rank first, live longer and are shared with every app; ones that never help are retired.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if open {
                ForEach(Array(items.enumerated()), id: \.offset) { _, l in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(l["project"].s) · \(fmtTime(l["saved"].optDbl, "d MMM"))\(l["expires"].optDbl.map { " · expires " + fmtTime($0, "d MMM") } ?? "")\(l["used"].int > 0 ? " · helped \(l["helped"].int) of \(l["used"].int) uses" : "")")
                                .font(.caption).foregroundStyle(Theme.muted)
                            Text(verbatim: l["text"].s).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Forget") { let id = l["id"].int; store.act({ AppState.change("lesson \(id) forgotten") { try Lessons.forget(id) } }) { _ in load() } }
                            .help("Stop adding this lesson to prompts")
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .onAppear(perform: load)
    }
    func load() { items = (try? Lessons.list()) ?? [] }
}

/// One usage row in plain words: "Claude plan · weekly limit · 40% · resets Sun 19:00 · live".
/// macOS Keychain permission and last direct read for one account, plus what to do when that read fails.
struct KeychainLine: View {
    @EnvironmentObject var store: Store
    let g: JSON
    var body: some View {
        let k = g["keychain"], p = g["provider"].s, kc = k["keychain"].s, ok = k["read"].s == "ok"
        let perm = ["allowed": "allowed", "not found": "no saved login found", "denied": "access denied",
                    "no answer": "permission prompt not answered", "error": "error", "": "not checked yet"][kc] ?? kc
        let fix = kc == "denied" || kc == "no answer"
            ? " Press Refresh and choose Always Allow, or allow it in Keychain Access › \(k["item"].s) › Access Control." : ""
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: ok ? "key.fill" : "key").foregroundStyle(ok ? Theme.accent : kc == "denied" || kc == "no answer" ? Theme.bad : Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Keychain (\(firstNonEmpty(k["item"].s, DirectUsage.items[p] ?? ""))): \(perm)"
                     + (k["ts"].dbl > 0 ? " · checked \(fmtTime(k["ts"].dbl, "HH:mm"))" : "")
                     + (ok ? " · read from \(k["source"].s)" : k["read"].s.isEmpty ? "" : " · \(k["read"].s)") + fix)
                    .foregroundStyle(Theme.muted).textSelection(.enabled)
            }
            Spacer()
            Picker("If it fails", selection: Binding(get: { g["fallback"].s }, set: { c in store.act { try Quota.answerFallback(p, c) } })) {
                Text("Ask me").tag("ask")
                Text("Fall back").tag("always")
                Text("Don't fall back").tag("never")
            }
            .fixedSize()
            .help(p == "claude" ? "Claude's fallback is a tiny Claude run (~1.5k tokens)" : "Codex's fallback is the local Codex app-server (no tokens)")
        }
        .font(.caption)
    }
}

struct UsageRow: View {
    let u: JSON
    var body: some View {
        let empty = u["pct"].isNull
        GridRow {
            Text(Self.poolName(u["pool"].s)).foregroundStyle(Theme.text)
            Text(Self.windowName(u["win"].s)).foregroundStyle(Theme.muted)
            ProgressView(value: min(u["pct"].dbl, 100), total: 100).tint(u["pct"].dbl >= 90 ? Theme.bad : Theme.accent).frame(width: 140)
                .opacity(empty ? 0 : 1)
            Text(verbatim: empty ? "" : u["used"].s).monospacedDigit().foregroundStyle(Theme.text)
            Text(verbatim: empty ? "" : "resets \(u["resets"].s)").foregroundStyle(Theme.muted)
            Text(verbatim: Self.readingName(u) + (u["throttle"].s == "throttled" ? " · rate-limited" : "")).foregroundStyle(Theme.muted)
        }
        .font(.callout)
        .help(u["members"].s)
    }

    static func poolName(_ p: String) -> String {
        ["claude_sub": "Claude plan", "codex_sub": "ChatGPT plan (Codex)", "chatgpt_chat": "ChatGPT chat",
         "claude_api": "Anthropic API", "openai_api": "OpenAI API"][p] ?? p
    }
    static func windowName(_ w: String) -> String {
        ["five_hour": "5-hour limit", "seven_day": "weekly limit", "-": ""][w] ?? w.replacingOccurrences(of: "_", with: " ")
    }
    /// How the number was obtained, in plain words.
    static func readingName(_ u: JSON) -> String {
        switch u["label"].s {
        case "provider-reported": return "live"
        case "stale": return "out of date"
        case "unavailable": return u["billing"].s == "api" ? "not used (pay-per-use, off)" : "can't be read automatically"
        default: return u["label"].s
        }
    }
}
