// Usage: when work can go on, how each plan's window filled up and what ran meanwhile, and where the tokens went. The numbers are from StudioCore.Burn.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

struct UsagePage: View {
    @EnvironmentObject var store: Store
    @State private var burn: JSON = .null
    @State private var steps: JSON = [:]
    @State private var switches: [JSON] = []
    @State private var turn = 0
    private let clock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        let accounts = store.state["usage"].arr, busy = store.busy.contains("usage")
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Usage", about: "What is left of your plans, what used it, and when work goes on.") {
                if busy { ProgressView().controlSize(.small).padding(.top, 6) }
                Button {
                    store.act(key: "usage", {
                        let r = try Quota.refresh(force: true)
                        _ = try Quota.releaseWaits()
                        return ["ok": true, "message": J("Usage refreshed (\(Quota.said(r)))")]
                    }) { _ in load() }
                } label: { Label(busy ? "Reading…" : "Read now", systemImage: "arrow.clockwise") }.buttonStyle(Pill()).disabled(busy)
                    .help("Asks Claude and Codex now, through your sign-ins in the macOS Keychain. It costs no tokens. The open app does it every five minutes")
            }
            if burn.isNull { ProgressView().frame(maxWidth: .infinity) } else {
                NextWork(next: burn["next"], plans: burn["plans"].arr)
                PagePart("Your plans", "How each window filled up, and when the studio's agents ran. The upper part of it is kept for you.") {
                    ForEach(burn["plans"].arr, id: \.["provider"].s) { p in
                        PlanCard(plan: p, account: accounts.first { $0["provider"] == p["provider"] } ?? [:], reload: load)
                    }
                    if !unread.isEmpty { Text(unread).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                }
                SpentPart(turn: turn)
                StepsPart(d: steps, switches: switches)
            }
        }
        .onAppear { load() }.onReceive(clock) { _ in load() }
    }

    private var unread: String {
        let names = burn["unread"].strings
        var said: [String] = []
        if names.contains("chatgpt_chat") { said.append("ChatGPT's chat has a limit of its own, which only its model picker shows.") }
        if names.contains("claude_api") || names.contains("openai_api") { said.append("API keys that the studio does not use are not counted here.") }
        return said.joined(separator: " ")
    }

    private func load(then: @escaping () -> Void = {}) {
        DispatchQueue.global(qos: .userInitiated).async {
            let b = (try? Burn.report()) ?? [:], s = (try? Spans.stats(days: 7)) ?? [:], w = (try? Spans.recentSwitches(5)) ?? []
            DispatchQueue.main.async { burn = b; steps = s; switches = w; turn += 1; then() }
        }
    }
}

/// The page's answer: can work start, with which plan and for how long, or else when.
private struct NextWork: View {
    let next: JSON, plans: [JSON]
    private var plan: JSON { plans.first { $0["provider"] == next["provider"] } ?? [:] }
    private var tight: JSON { plan["windows"].arr.first { $0["id"] == plan["tight"] } ?? [:] }

    var body: some View {
        let now = next["now"].truthy, at = next["at"].dbl
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: now ? "play.circle.fill" : "hourglass").foregroundStyle(now ? Theme.good : Theme.warn).font(.title2)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(now ? "Work can start now" : at > 0 ? "Work goes on \(Crew.when(next["at"]))" : "No work can start").font(.title2.weight(.medium)).foregroundStyle(Theme.text)
                        Spacer(minLength: 12)
                        if at > 0 { Text("in \(fmtSpan(at - Date().timeIntervalSince1970))").font(.callout).monospacedDigit().foregroundStyle(Theme.muted) }
                    }
                    Text(why).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var why: String {
        let name = next["name"].s, waits = next["waiting"].int, waiting = waits == 0 ? "" : " \(waits) item\(waits == 1 ? " waits" : "s wait") for it."
        if next["now"].truthy {
            if next["unread"].truthy { return "\(name) has not said yet how much is left, so only a few runs an hour start. Read now asks for it." }
            let others = next["open"].strings.filter { $0 != name }, also = others.isEmpty ? "" : " \(others.joined(separator: " and ")) can take work, too."
            if plan["key"].truthy { return "\(name) runs on your API key, with \(Int(next["room"].dbl))% of its limit left this month." + also }
            return "\(name) has \(Int(next["room"].dbl))% before the part kept for you begins." + (tight["pace"]["full_at"].isNull ? "" : " At the present pace that is \(Crew.when(tight["pace"]["full_at"])).") + also
        }
        guard next["at"].dbl > 0 else { return plans.filter { $0["on"].truthy }.map { "\($0["name"].s): \($0["reason"].s)." }.joined(separator: " ") + waiting }
        guard next["full"].truthy else { return (next["reason"].s == "throttled" ? "\(name) refused more work for now, and the studio asks again then." : "\(name): \(next["reason"].s).") + " Until then nothing starts." + waiting }
        let window = Quota.windowName(next["win"].s).replacingOccurrences(of: " limit", with: "")
        return "Then \(name)'s \(["5-hour": "five hours begin", "weekly": "week begins"][window] ?? "limit begins") again. Until then nothing starts: what is left of your plans is kept for you." + waiting
    }
}

/// How the steps of the last days held up, and when the studio had to change to another plan.
private struct StepsPart: View {
    let d: JSON, switches: [JSON]
    private static let names = ["verify": "Tests", "acceptance_gate": "Acceptance", "device": "Real device", "qa_unresolved": "Open questions"]
    static func name(_ step: String) -> String { names[step] ?? Crew.step(step) }

    var body: some View {
        let rows = d["steps"].arr.sorted { $0["runs"].dbl * $0["avg_s"].dbl > $1["runs"].dbl * $1["avg_s"].dbl }, most = max(1, rows.map { $0["runs"].dbl * $0["avg_s"].dbl }.max() ?? 1)
        PagePart("How the steps held up", summary) {
            if !rows.isEmpty {
                Card {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                        GridRow { ForEach(["Step", "Time", "", "Each", "Runs", "Tokens a run"], id: \.self) { Text($0).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted) } }
                        ForEach(rows, id: \.["step"].s) { row($0, most) }
                    }
                }
            }
            if !switches.isEmpty {
                Card {
                    Text("When a plan was full, another took over").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    ForEach(Array(switches.enumerated()), id: \.offset) { _, x in changed(x) }
                }
            }
        }
    }

    private var summary: String {
        guard d["step_runs"].int > 0 else { return "Nothing ran in the last 7 days." }
        let n = d["works"].int, bad = d["steps"].arr.reduce(0) { $0 + $1["failures"].int }
        return "Last 7 days: \(n) item\(n == 1 ? "" : "s"), half of them done in \(fmtSpan(d["item_min"].dbl * 60)) or less, and tests took \(d["tests_pct"].int)% of the time. "
            + (bad == 0 ? "No step failed." : "\(bad) of \(d["step_runs"].int) steps failed.")
    }

    private func row(_ s: JSON, _ most: Double) -> some View {
        let runs = s["runs"].int, bad = s["failures"].int, secs = s["runs"].dbl * s["avg_s"].dbl, fresh = s["input"].int + s["output"].int
        return GridRow {
            Label { Text(Self.name(s["step"].s)).foregroundStyle(Theme.text) } icon: { Image(systemName: Track.crew(s["step"].s).icon).foregroundStyle(Theme.accent).frame(width: 18) }
            GeometryReader { g in Capsule().fill(fresh > 0 ? Theme.accent : Theme.muted.opacity(0.6)).frame(width: max(3, g.size.width * secs / most)) }.frame(minWidth: 60, maxWidth: .infinity).frame(height: 6)
            Text(fmtSpan(secs)).foregroundStyle(Theme.text)
            Text(fmtSpan(s["avg_s"].dbl)).foregroundStyle(Theme.muted)
            HStack(spacing: 6) {
                Text(verbatim: "\(runs)").foregroundStyle(Theme.text)
                if bad > 0 { Label("\(bad) failed", systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon).font(.caption).foregroundStyle(Theme.warn) }
            }
            Text(fresh > 0 && runs > 0 ? fmtTokens(fresh / runs) : "no agent").foregroundStyle(fresh > 0 ? Theme.text : Theme.muted)
        }
        .font(.callout).monospacedDigit().lineLimit(1)
        .help(fresh > 0 ? "\(fmtTokens(s["input"].int)) read, \(fmtTokens(s["output"].int)) written, \(fmtTokens(s["cached"].int)) from the cache, \(s["retries"].int) done again after a failure" : "The studio does this step itself: it costs no tokens")
    }

    private func changed(_ x: JSON) -> some View {
        let name = { (p: String) in Quota.groups.first { $0.1 == p }?.0 ?? p.capitalized }
        let why = x["why"].s.replacingOccurrences(of: ", provider-reported", with: "")
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Crew.when(x["ts"])).foregroundStyle(Theme.muted).monospacedDigit().frame(width: 92, alignment: .leading)
            Text("\(x["project"].s) #\(String(x["work"].int)), \(Self.name(x["node"].s)): \(name(x["from"].s)) → \(name(x["to"].s))").foregroundStyle(Theme.text)
            Text(why).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail).help(why)
            Spacer(minLength: 0)
        }.font(.callout)
    }
}
