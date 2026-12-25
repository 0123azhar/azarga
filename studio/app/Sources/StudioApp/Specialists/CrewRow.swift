// One specialist: a line that says where its next run goes and how its runs held up; opened, the reasons, the record, its tools and what it is told.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct CrewRow: View {
    @EnvironmentObject var store: Store
    let s: JSON, m: JSON, scope: Scope
    @State private var told = false
    private var open: Bool { store.specialist == s["name"].s }

    var body: some View {
        let next = s["next"], step = next["step"].s
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { store.specialist = open ? "" : s["name"].s } } label: {
                HStack(spacing: 12) {
                    Image(systemName: s["custom"].truthy ? "person" : Crew.icon(step)).foregroundStyle(Theme.accent).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Crew.name(s["name"].s, m)).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                        Text(subtitle).font(.caption).foregroundStyle(Theme.muted)
                    }.frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        target(next)
                        Text(origin(next)).font(.caption).foregroundStyle(next["provider"].s.isEmpty ? Theme.warn : Theme.muted).lineLimit(1)
                    }.frame(width: 190, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                        RecordBar(record: s["record"].arr)
                        Text(RecordBar(record: s["record"].arr).words).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }.frame(width: 120)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(open ? "Closes the details" : "Shows why, the record, the tools and the instructions")
            if open {
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 18) { nextRun(next); record; tools; instructions }.padding(16)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(open ? Theme.accent.opacity(0.6) : Theme.line))
        .id(s["name"].s)
    }

    private var subtitle: String {
        if s["custom"].truthy { return "Your own, as \(s["role"].s)" }
        let only = s["only"].strings
        return s["steps"].strings.map(Crew.step).joined(separator: ", ") + (only.isEmpty ? "" : ", for a " + only.joined(separator: " or ")) + (s["name"].s == "software_engineering" ? ", for tools and scripts" : "")
    }

    @ViewBuilder private func target(_ n: JSON) -> some View {
        let t = Crew.target(n), waits = n["provider"].s.isEmpty
        if t["provider"].s.isEmpty { Label("Nobody may take it", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.bad).lineLimit(1) }
        else {
            HStack(spacing: 5) {
                Text(Crew.model(t["provider"].s, t["model"].s, m)).font(.callout.weight(.medium)).foregroundStyle(waits ? Theme.muted : Theme.text)
                Text(t["effort"].s).font(.callout).foregroundStyle(Theme.muted)
                if !n["source"].s.isEmpty { Image(systemName: n["failover"].truthy ? "arrow.triangle.swap" : "pin.fill").font(.caption2).foregroundStyle(n["failover"].truthy ? Theme.warn : Theme.accent) }
            }.lineLimit(1)
        }
    }
    private func origin(_ n: JSON) -> String {
        if n["provider"].s.isEmpty { return n["until"].isNull ? "Open to see why" : "\(n["then"]["provider"].s.capitalized), waits until \(Crew.when(n["until"]))" }
        return n["provider"].s.capitalized + (n["failover"].truthy ? ", stands in" : n["source"].s.isEmpty ? "" : ", your choice")
    }

    // ------------------------------------------------------------ why there
    private func nextRun(_ n: JSON) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Where the next run goes")
            ForEach(Array(n["candidates"].arr.enumerated()), id: \.offset) { i, c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: i == 0 ? "checkmark.circle.fill" : "circle").foregroundStyle(i == 0 ? Theme.good : Theme.muted)
                    Text("\(c["provider"].s.capitalized) \(Crew.model(c["provider"].s, c["model"].s, m)), \(c["effort"].s)").foregroundStyle(Theme.text)
                    Text(facts(c)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(String(format: "%.2f", c["score"].dbl)).monospacedDigit().foregroundStyle(Theme.muted).help("The router's score: half the record, a third the room left, less for the provider that wrote the code")
                }.font(.callout)
            }
            ForEach(Array(n["skipped"].arr.enumerated()), id: \.offset) { _, x in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "minus.circle").foregroundStyle(Theme.muted)
                    Text(x["provider"].s.capitalized).foregroundStyle(Theme.muted)
                    Text(x["why"].s + (x["until"].dbl > now() ? ", until \(Crew.when(x["until"]))" : "")).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }.font(.callout)
            }
            if ["engineer", "qa"].contains(s["role"].s) {
                Text(s["role"].s == "qa" ? "A first review. A fault that was reported before gets a stronger model." : "A first try. A repair that fails, or a fault that was reported before, gets a stronger model.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                let mine = pin, provider = mine["provider"].s, list = provider.isEmpty ? m["providers"].arr.flatMap { $0["models"].strings } : info(provider)["models"].strings
                Text("Choose").foregroundStyle(Theme.muted)
                Choice(label: "Provider", value: provider, options: [""] + m["providers"].arr.map { $0["name"].s }, none: "Any provider") { set($0, "", Models.fitting(mine["effort"].s, provider: $0, model: "")) }
                Choice(label: "Model", value: mine["model"].s, options: [""] + list, none: "Model of the profile") { set(provider, $0, Models.fitting(mine["effort"].s, provider: provider, model: $0)) }
                Choice(label: "Effort", value: mine["effort"].s, options: [""] + (provider.isEmpty ? info(Crew.target(n)["provider"].s) : info(provider))["efforts"].strings, none: "Effort of the profile") { set(provider, mine["model"].s, $0) }
                if !mine.obj.values.allSatisfy(\.s.isEmpty) { Button("Reset") { set("", "", "") }.help("Inherit again here") }
            }.controlSize(.small).font(.callout)
        }
    }
    private func facts(_ c: JSON) -> String {
        var f = [c["decided"].int == 0 ? "no runs yet" : s["role"].s == "qa" ? "\(c["decided"].int) runs" : "held \(c["held"].int) of \(c["decided"].int)", "\(Int(c["headroom"].dbl))% room"]
        if !c["learned"].isNull, s["role"].s != "qa" { f.append("expected to hold \(Int(c["learned"].dbl * 100))%") }
        if c["same"].truthy { f.append("also wrote the code") }
        return f.joined(separator: " · ")
    }
    /// What is set for exactly this place.
    private var pin: JSON {
        let here = scope.key.isEmpty ? m["specialists"].arr.first { $0["name"].s == s["name"].s } ?? [:] : m["scoped"][scope.key][s["name"].s]
        return ["provider": J(here["provider"].s), "model": J(here["model"].s), "effort": J(here["effort"].s)]
    }
    private func info(_ provider: String) -> JSON { m["providers"].arr.first { $0["name"].s == provider } ?? [:] }
    private func set(_ p: String, _ mo: String, _ e: String) { store.pin(s["name"].s, Crew.name(s["name"].s, m), p, mo, e, scope) }

    // ------------------------------------------------------------ how it went
    @ViewBuilder private var record: some View {
        let rows = s["record"].arr
        VStack(alignment: .leading, spacing: 8) {
            heading("How its runs held up")
            if rows.isEmpty { Text("It has not run yet.").font(.callout).foregroundStyle(Theme.muted) }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        Text(Crew.model(r["provider"].s, r["model"].s, m)).foregroundStyle(Theme.text).help("\(r["provider"].s) \(r["model"].s)")
                        RecordBar(record: [r]).frame(width: 110)
                        Text(RecordBar(record: [r]).words)
                        Text(r["minutes"].isNull ? "" : "usually \(WorkTime.spoken(r["minutes"].dbl))")
                        Text(r["tokens"].isNull ? "" : "\(WorkTime.value(r["tokens"].dbl, "tokens")) fresh tokens")
                    }.font(.callout).foregroundStyle(Theme.muted)
                }
            }
            if !s["verdict"].s.isEmpty { Text(s["verdict"].s).font(.callout).foregroundStyle(Theme.text) }
            if s["role"].s == "engineer", rows.count > 1 { Text("Stronger models get the harder work, so compare with care.").font(.caption).foregroundStyle(Theme.muted) }
        }
    }

    // ------------------------------------------------------------ with what
    @ViewBuilder private var tools: some View {
        let all = s["tools"].arr, used = all.filter { $0["used"].int > 0 || !$0["on"].truthy }, idle = all.filter { $0["used"].int == 0 && $0["on"].truthy }, runs = s["runs"].int
        let shared = store.crew["crew"].arr.filter { $0["role"].s == s["role"].s && $0["name"].s != s["name"].s }.map { Crew.name($0["name"].s, m) }
        if !s["custom"].truthy {
            VStack(alignment: .leading, spacing: 8) {
                heading("Tools")
                Text("Click one to switch it on or off for future runs." + (shared.isEmpty ? "" : " Shared with \(shared.joined(separator: " and "))."))
                    .font(.caption).foregroundStyle(Theme.muted)
                FlowLayout(spacing: 6) { ForEach(used, id: \.["name"].s, content: tool) }
                if !idle.isEmpty {
                    Text(runs == 0 ? "On, and no run yet to say what is needed" : "On, and never used in \(runs) runs. Each one is described to the agent in every run.")
                        .font(.caption).foregroundStyle(Theme.muted).padding(.top, 4)
                    FlowLayout(spacing: 6) { ForEach(idle, id: \.["name"].s, content: tool) }
                }
            }
        }
    }
    private func tool(_ t: JSON) -> some View {
        let on = t["on"].truthy, n = t["used"].int, bad = t["bad"].int, name = t["name"].s, role = s["role"].s
        return Button {
            store.act { AppState.change("\(on ? "Removed" : "Enabled") \(name) for \(role)") { try MCPServer.setTool(role, name, enabled: !on) } }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark" : "minus").font(.caption2.weight(.bold)).foregroundStyle(on ? Theme.good : Theme.muted)
                Text(name).font(.caption.monospaced()).foregroundStyle(on ? Theme.text : Theme.muted).strikethrough(!on)
                if n > 0 { Text("\(n)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted) }
                if bad > 0 { Text("\(bad) failed").font(.caption.monospacedDigit()).foregroundStyle(Theme.warn) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(Theme.raised.opacity(on ? 1 : 0.4))).contentShape(Capsule())
        }
        .buttonStyle(.plain).help(m["tools"]["descriptions"][name].s)
        .accessibilityLabel("\(name), \(on ? "on" : "off"), used \(n) times")
    }

    // ------------------------------------------------------------ what it is told
    private var instructions: some View {
        DisclosureGroup(isExpanded: $told) {
            VStack(alignment: .leading, spacing: 8) {
                Text(s["prompt"].s).font(.callout).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("May change: " + s["write"].strings.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(Theme.muted)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        } label: { heading("What it is told") }
    }
    private func heading(_ t: String) -> some View { Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text) }
}
