// What keeps going wrong: every pattern with its cause, its last days, what to do, whether it is gone, and a brief that hands it to an agent.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// 7 or 30 days, for every panel that looks back.
struct PeriodPicker: View {
    @Binding var days: Int
    var body: some View {
        Picker("Period", selection: $days) { Text("7 days").tag(7); Text("30 days").tag(30) }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }
}

struct PatternsPanel: View {
    @EnvironmentObject var store: Store
    let openWork: (Int) -> Void
    @State private var days = 7
    @State private var all: [JSON]? = nil
    @State private var error = ""
    @State private var showRest = false

    var body: some View {
        let list = all ?? [], act = list.filter { $0["attention"].truthy }
        let watched = list.filter { !$0["attention"].truthy && ($0["decided"].truthy || $0["state"].s == "gone") }
        let rare = list.filter { !$0["attention"].truthy && !watched.contains($0) && Self.defect($0) }
        let normal = list.filter { !$0["attention"].truthy && !watched.contains($0) && !Self.defect($0) }
        HStack(alignment: .firstTextBaseline) {
            Text(all == nil ? "Reading the records…" : act.isEmpty ? "Nothing needs a fix" : "\(act.count) to fix").font(.title2.weight(.semibold)).foregroundStyle(Theme.text)
            Spacer()
            PeriodPicker(days: $days)
        }
        if !error.isEmpty { Text(verbatim: error).foregroundStyle(Theme.bad) }
        ForEach(act, id: \.self["id"].s) { p in Card { PatternRow(p: p, openWork: openWork, reload: load) } }
        if !watched.isEmpty { group("Fixed or accepted", "Watched: a pattern moves up again by itself when it returns.", watched) }
        if !rare.isEmpty { group("Rare", "Single incidents. One moves up when it happens three times and in more than one item or day.", rare, compact: true) }
        if !normal.isEmpty {
            Card {
                DisclosureGroup(isExpanded: $showRest) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(normal, id: \.self["id"].s) { p in Divider().overlay(Theme.line); PatternRow(p: p, compact: true, openWork: openWork, reload: load) }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("\(normal.count) that need no fix: red tests, waits for you, slips that agents corrected").foregroundStyle(Theme.text)
                }
            }
        }
        if all != nil, list.isEmpty, error.isEmpty { Card { Text("No failures recorded in \(days) days.").foregroundStyle(Theme.muted) } }
        Color.clear.frame(height: 0).onAppear(perform: load).onChange(of: days) { load() }
    }

    static func defect(_ p: JSON) -> Bool { Patterns.Cause(rawValue: p["cause"].s)?.needsFix ?? true }

    func group(_ title: String, _ about: String, _ items: [JSON], compact: Bool = false) -> some View {
        Card(title: title) {
            Text(about).font(.caption).foregroundStyle(Theme.muted)
            ForEach(items, id: \.self["id"].s) { p in Divider().overlay(Theme.line); PatternRow(p: p, compact: compact, openWork: openWork, reload: load) }
        }
    }

    func load() {
        let n = days
        store.fetch({ .array(try Patterns.find(days: n).map(\.json)) }) { r in
            guard n == days else { return }
            error = r["error"].s
            all = r.arr
        }
    }
}

struct PatternRow: View {
    @EnvironmentObject var store: Store
    let p: JSON
    var compact = false                               // one line until its details are asked for
    let openWork: (Int) -> Void, reload: () -> Void
    @State private var details = false
    @State private var deciding = ""                  // "fixed" or "expected" while its reason is asked for
    @State private var note = ""

    var body: some View {
        let defect = PatternsPanel.defect(p), decided = p["decided"].truthy, full = !compact || details
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: full ? .top : .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(p["count"].int)×").font((compact ? Font.body : .title3).weight(.semibold).monospacedDigit()).foregroundStyle(Theme.text)
                        Text(verbatim: p["title"].s).font(.body.weight(.medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                        Chip(text: p["cause_label"].s, color: defect ? Theme.warn : Theme.muted)
                        if p["state"].s == "returned" { Chip(text: "came back", color: Theme.bad) }
                        if p["state"].s == "gone" { Chip(text: "gone", color: Theme.good) }
                    }
                    if full {
                        Text(verbatim: p["means"].s).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        if defect, !decided { Text(verbatim: p["todo"].s).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
                        if defect || decided, !p["proof"].s.isEmpty { Text(verbatim: p["proof"].s).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                        if defect, !details, let e = p["examples"].arr.first { Text(verbatim: e["error"].s).font(.caption.monospaced()).foregroundStyle(Theme.muted).lineLimit(1).help(e["error"].s) }
                    }
                }
                Spacer(minLength: 0)
                if full {
                    VStack(alignment: .trailing, spacing: 3) {
                        DayBars(days: p["days"].arr.map(\.int))
                        Text(verbatim: facts).font(.caption).foregroundStyle(Theme.muted)
                    }
                    .fixedSize()
                } else {
                    Text(verbatim: facts).font(.caption).foregroundStyle(Theme.muted)
                    toggle
                }
            }
            if full { actions(defect: defect, decided: decided) }
            if details { more }
        }
    }

    private func actions(defect: Bool, decided: Bool) -> some View {
        HStack(spacing: 6) {
            if defect {
                Button { copyBrief() } label: { Label("Copy brief for an agent", systemImage: "text.bubble") }.buttonStyle(Pill(primary: p["attention"].truthy))
                    .help("What happens, examples, where to look, what was tried and when it is done: paste it into Claude Code or Codex in the azarga repository")
                if decided { Button("Open again") { decide("open", "") }.buttonStyle(Pill()) } else {
                    Button("Fixed…") { note = ""; deciding = "fixed" }.buttonStyle(Pill()).help("Watch it from now on: enough calls without it prove the fix, and it comes back up when it returns")
                    Button("Accept…") { note = ""; deciding = "expected" }.buttonStyle(Pill()).help("Never raise it again")
                }
            }
            toggle
        }
        .popover(isPresented: Binding(get: { !deciding.isEmpty }, set: { if !$0 { deciding = "" } }), arrowEdge: .bottom) { reason }
    }

    private var toggle: some View { Button(details ? "Hide details" : "Details") { details.toggle() }.buttonStyle(Pill()) }

    private var facts: String {
        let last = AppState.when(p["last"].dbl), before = p["before"].int
        return (before > 0 ? "\(before)× the period before · " : "") + "last \(last)"
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: p["extent"].s)
                .font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(p["examples"].arr.enumerated()), id: \.offset) { _, e in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if e["work"].int > 0 { Button("#\(e["work"].int)") { openWork(e["work"].int) }.buttonStyle(.bordered).controlSize(.small).help("Open work #\(e["work"].int)") }
                    Text(verbatim: e["error"].s).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(Array(p["history"].arr.enumerated()), id: \.offset) { _, h in
                Label {
                    Text(verbatim: "\(fmtTime(h["at"].dbl, "d MMM yyyy")) \(h["version"].s), \(h["state"].s == "expected" ? "accepted" : h["state"].s): \(h["note"].s)").font(.callout).foregroundStyle(Theme.text)
                } icon: { Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.muted) }
            }
        }
        .padding(.top, 2)
    }

    private var reason: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(deciding == "fixed" ? "What was changed?" : "Why is it fine as it is?").font(.headline)
            PromptField(prompt: deciding == "fixed" ? "Prompts name the tools in full" : "Costs one turn, and the agent goes on", text: $note)
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised)).frame(width: 340)
            Text("Whoever looks at it next reads this, also when it comes back.").font(.caption).foregroundStyle(Theme.muted)
            HStack {
                Spacer()
                Button("Cancel") { deciding = "" }.buttonStyle(Pill())
                Button("Save") { decide(deciding, note) }.buttonStyle(Pill(primary: true)).disabled(note.trimmed.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    private func decide(_ state: String, _ why: String) {
        let id = p["id"].s
        deciding = ""
        store.act({
            try Patterns.mark(id, as: state, note: why, by: "app")
            return ["ok": true, "message": J(state == "fixed" ? "Watched from now on" : state == "expected" ? "It stays quiet from now on" : "Open again")]
        }) { _ in reload() }
    }

    private func copyBrief() {
        let id = p["id"].s, days = p["days"].arr.count
        store.fetch({ J(try Patterns.brief(id, days: days)) }) { r in
            guard r["error"].s.isEmpty else { store.say(r["error"].s, failed: true); return }
            copyText(r.s)
            store.say("Brief copied: paste it into Claude Code or Codex in the azarga repository")
        }
    }
}

/// One bar for each day, today at the right. Days without a failure keep a thin line, so that the gaps can be read.
struct DayBars: View {
    let days: [Int]
    var body: some View {
        let most = max(1, days.max() ?? 1), width: CGFloat = days.count > 10 ? 4 : 12
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, n in
                UnevenRoundedRectangle(topLeadingRadius: min(3, width / 2), topTrailingRadius: min(3, width / 2))
                    .fill(n == 0 ? Theme.line : Theme.series[0]).frame(width: width, height: n == 0 ? 2 : max(4, 30 * CGFloat(n) / CGFloat(most)))
                    .frame(height: 30, alignment: .bottom).contentShape(Rectangle()).help("\(day(days.count - 1 - i)): \(n)")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("By day, oldest first: " + days.map(String.init).joined(separator: ", "))
    }
    private func day(_ back: Int) -> String { back == 0 ? "Today" : back == 1 ? "Yesterday" : fmtTime(now() - Double(back) * 86400, "EEE d MMM") }
}
