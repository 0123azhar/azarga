// Diagnostics: the studio looking at itself, in the order a person asks. Health: does anything stop work now, and what do I do about it?
// Patterns: what keeps going wrong, who has to act, is it gone? Time: where do the hours go, and what does each stage catch? Then the
// tools to dig: one work item's trace, a guarded read-only SQL console, the logs, and the system (disk, debug bundles, environment).
// Data comes from StudioCore (Triage, Patterns, WorkTime, Diag, RunDump, Replay); everything shown is redacted like the bundle.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

/// 0.4 s, 12.5 s, 7 min, 2 h 5 min.
func spanTime(_ s: Double) -> String {
    if s < 1 { return "\(Int(s * 1000)) ms" }
    if s < 90 { return String(format: "%.1f s", s) }
    let m = Int(s / 60)
    return m < 90 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
}

struct DiagnosticsPage: View {
    enum Tab: String, CaseIterable {
        case health, patterns, time, work, database, logs, system
        var title: String { self == .work ? "Work item" : rawValue.capitalized }
    }
    @EnvironmentObject var store: Store
    @State private var work = 0
    @State private var query = "SELECT id, project, kind, state, stage, attempts, title FROM work ORDER BY id DESC LIMIT 50"
    @State private var runs = 0                       // bumped to run `query` from another tab
    @State private var log = ""

    private var tab: Tab { Tab(rawValue: store.diagnosticsTab) ?? .health }
    private func open(_ t: Tab) { store.diagnosticsTab = t.rawValue }
    private func open(work id: Int) { work = id; open(.work) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Diagnostics").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
                Spacer()
                let remote = Config.get("security.remote.diagnostics").truthy
                Chip(text: remote ? "Remote apps: SQL and logs too" : "Remote apps: summaries only", color: remote ? Theme.warn : Theme.muted)
                    .help("What a signed-in remote app (ChatGPT) may read through studio_diagnostics. Change it under Privacy & Security.")
            }
            Text(about).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                tabs.pickerStyle(.segmented).fixedSize()
                tabs.pickerStyle(.menu).fixedSize()
            }
            switch tab {
            case .health: HealthPanel(runQuery: { query = $0; runs += 1; open(.database) }, openWork: { open(work: $0) }, open: { open($0) })
            case .patterns: PatternsPanel(openWork: { open(work: $0) })
            case .time: TimePanel(openWork: { open(work: $0) })
            case .work: WorkPanel(work: $work, openLog: { log = $0; open(.logs) })
            case .database: SQLPanel(query: $query, runs: runs)
            case .logs: LogPanel(file: $log)
            case .system: DiskPanel(); BundlePanel(work: work); EnvPanel()
            }
        }
    }

    private var about: String {
        switch tab {
        case .health: return "What stops work or puts something at risk now, and what to do about it."
        case .patterns: return "Failures that keep happening, grouped by cause: who has to act, and whether a fix has held."
        case .time: return "Where the hours of your work items go, and what every stage costs and catches."
        case .work: return "One work item: why it runs or does not, everything it did on one time axis, and its evidence."
        case .database: return "The studio's records, read-only and with secrets removed."
        case .logs: return "The newest lines of every log, with secrets removed."
        case .system: return "What fills the disk, debug bundles for somebody else, and the versions a run depends on."
        }
    }

    var tabs: some View {
        Picker("Show", selection: Binding(get: { tab }, set: { open($0) })) { ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
    }
}

struct HealthPanel: View {
    @EnvironmentObject var store: Store
    let runQuery: (String) -> Void, openWork: (Int) -> Void, open: (DiagnosticsPage.Tab) -> Void
    @State private var findings: [JSON]? = nil
    @State private var at = 0.0
    @State private var showFine = false
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        let all = findings ?? [], act = all.filter { $0["level"].s != "ok" }, fine = all.filter { $0["level"].s == "ok" }
        let bad = act.contains { $0["level"].s == "problem" }
        Card {
            HStack(spacing: 14) {
                Image(systemName: findings == nil ? "stethoscope" : bad ? "xmark.octagon.fill" : "checkmark.seal.fill")
                    .font(.system(size: 30)).foregroundStyle(findings == nil ? Theme.muted : bad ? Theme.bad : Theme.good).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    let head = Diag.headline(problems: act.filter { $0["level"].s == "problem" }.count, warnings: act.filter { $0["level"].s == "warning" }.count)
                    Text(findings == nil ? "Checking…" : head.title).font(.title2.weight(.semibold)).foregroundStyle(Theme.text)
                    Text([findings == nil ? "" : head.more, at > 0 ? "checked at \(fmtTime(at, "HH:mm"))" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                if findings == nil { ProgressView().controlSize(.small) }
                Button { load() } label: { Label("Check again", systemImage: "arrow.clockwise") }.buttonStyle(Pill())
            }
            ForEach(act, id: \.self["id"].s) { f in
                Divider().overlay(Theme.line)
                FindingRow(f: f, runQuery: runQuery, openWork: openWork, open: open) { load() }
            }
        }
        if !fine.isEmpty {
            Card {
                DisclosureGroup(isExpanded: $showFine) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(fine, id: \.self["id"].s) { f in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.good).accessibilityLabel("OK")
                                Text(verbatim: f["title"].s).font(.callout).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    .help(f["detail"].strings.joined(separator: "\n"))
                                Spacer(minLength: 0)
                                if !f["query"].s.isEmpty { Button("Show data") { runQuery(f["query"].s) }.buttonStyle(.borderless).font(.callout) }
                            }
                        }
                    }
                    .padding(.top, 8)
                } label: { Text("\(fine.count) checks passed").foregroundStyle(Theme.text) }
            }
        }
        Color.clear.frame(height: 0).onAppear(perform: load).onReceive(timer) { _ in load() }
    }

    func load() { store.refreshTriage { findings = $0; at = now() } }
}

struct FindingRow: View {
    @EnvironmentObject var store: Store
    let f: JSON
    let runQuery: (String) -> Void, openWork: (Int) -> Void, open: (DiagnosticsPage.Tab) -> Void, changed: () -> Void
    static let fixes = ["start": "Start the studio", "resume": "Resume everything", "usage": "Read the usage again", "spans": "Close them"]

    var body: some View {
        let problem = f["level"].s == "problem", dig = f["dig"].s, id = f["id"].s
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: problem ? "xmark.octagon.fill" : "exclamationmark.triangle.fill").foregroundStyle(problem ? Theme.bad : Theme.warn)
                .accessibilityLabel(problem ? "Problem" : "Warning")
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: f["title"].s).font(.body.weight(.medium)).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !f["todo"].s.isEmpty { Text(verbatim: f["todo"].s).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
                ForEach(Array(f["detail"].strings.enumerated()), id: \.offset) { _, d in
                    Text(verbatim: d).font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(2).help(d)
                }
                FlowLayout {
                    if let title = Self.fixes[f["fix"].s] {
                        Button(title) { store.act(key: "diagnostics-" + f["fix"].s, { [fix = f["fix"].s] in try Diag.fix(fix) }) { _ in changed() } }
                            .buttonStyle(Pill(primary: true)).disabled(store.busy.contains("diagnostics-" + f["fix"].s))
                    }
                    if id == "patterns" { Button("Open Patterns") { open(.patterns) }.buttonStyle(Pill(primary: true)) }
                    if id == "disk" { Button("Open System") { open(.system) }.buttonStyle(Pill(primary: true)) }
                    if id == "logs" { Button("Open Logs") { open(.logs) }.buttonStyle(Pill(primary: true)) }
                    if id != "patterns" {
                        ForEach(f["works"].arr.map(\.int), id: \.self) { w in Button("Work #\(w)") { openWork(w) }.buttonStyle(Pill()).help("Diagnosis, time axis and evidence of work #\(w)") }
                    }
                    if !f["query"].s.isEmpty { Button("Show data") { runQuery(f["query"].s) }.buttonStyle(Pill()).help(f["query"].s) }
                }
            }
            Spacer(minLength: 0)
        }
        .help(dig.hasPrefix("sql: ") ? "" : dig)
    }
}
