// Diagnostics: the studio looking at itself. The live triage (what looks wrong, worst first, each with where to dig), one work
// item's diagnosis, span waterfall and evidence, a guarded read-only SQL console over the redacted database, the logs, what fills
// the disk, debug bundles (export, replay on the Sim provider, Perfetto and OpenTelemetry traces) and the environment.
// Data comes from StudioCore.Diag, RunDump and Replay; everything shown is redacted like the bundle.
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
    enum Tab: String, CaseIterable { case triage = "Triage", work = "Work item", sql = "Database", logs = "Logs", disk = "Disk", bundles = "Bundles", env = "Environment" }
    @EnvironmentObject var store: Store
    @State private var tab = Tab.triage
    @State private var work = 0
    @State private var query = "SELECT id, project, kind, state, stage, attempts, title FROM work ORDER BY id DESC LIMIT 50"
    @State private var runs = 0                       // bumped to run `query` from another tab
    @State private var log = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Diagnostics").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
                Spacer()
                let remote = Config.get("security.remote.diagnostics").truthy
                Chip(text: remote ? "Remote apps: SQL and logs too" : "Remote apps: triage and traces", color: remote ? Theme.warn : Theme.muted)
                    .help("What a signed-in remote app (ChatGPT) may read through studio_diagnostics. Change it under Privacy & Security.")
            }
            Text("Why the studio misbehaves, from its own data: what looks wrong now, each work item's trace, the database, logs and disk. Secrets are always redacted; nothing here changes the studio except the buttons that say so.")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                tabs.pickerStyle(.segmented).fixedSize()
                tabs.pickerStyle(.menu).fixedSize()
            }
            switch tab {
            case .triage: TriagePanel(runQuery: { query = $0; runs += 1; tab = .sql }, openWork: { work = $0; tab = .work }, open: { tab = $0 })
            case .work: WorkPanel(work: $work, openLog: { log = $0; tab = .logs })
            case .sql: SQLPanel(query: $query, runs: runs)
            case .logs: LogPanel(file: $log)
            case .disk: DiskPanel()
            case .bundles: BundlePanel(work: work)
            case .env: EnvPanel()
            }
        }
    }

    var tabs: some View {
        Picker("Show", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden()
    }
}

struct TriagePanel: View {
    @EnvironmentObject var store: Store
    let runQuery: (String) -> Void, openWork: (Int) -> Void, open: (DiagnosticsPage.Tab) -> Void
    @State private var findings: [JSON]? = nil
    @State private var at = 0.0
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        let bad = findings?.filter { $0["level"].s == "problem" }.count ?? 0, warn = findings?.filter { $0["level"].s == "warning" }.count ?? 0
        Card {
            HStack(spacing: 12) {
                Image(systemName: bad > 0 ? "stethoscope.circle.fill" : warn > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                    .font(.system(size: 28)).foregroundStyle(bad > 0 ? Theme.bad : warn > 0 ? Theme.warn : Theme.good).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(findings == nil ? "Checking…" : "\(bad) problem\(bad == 1 ? "" : "s"), \(warn) warning\(warn == 1 ? "" : "s")")
                        .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                    Text("From the database, the scheduler, providers and the newest logs" + (at > 0 ? ", \(fmtTime(at, "HH:mm:ss"))" : "") + ". Worst first.")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                if findings == nil { ProgressView().controlSize(.small) }
                Button { load() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.buttonStyle(Pill())
            }
            ForEach(Array((findings ?? []).enumerated()), id: \.offset) { _, f in
                Divider().overlay(Theme.line)
                FindingRow(f: f, runQuery: runQuery, openWork: openWork, open: open)
            }
        }
        .onAppear(perform: load).onReceive(timer) { _ in load() }
    }

    func load() { store.refreshTriage { findings = $0; at = now() } }
}

struct FindingRow: View {
    let f: JSON
    let runQuery: (String) -> Void, openWork: (Int) -> Void, open: (DiagnosticsPage.Tab) -> Void
    var body: some View {
        let level = f["level"].s, dig = f["dig"].s
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: level == "problem" ? "xmark.octagon.fill" : level == "warning" ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(level == "problem" ? Theme.bad : level == "warning" ? Theme.warn : Theme.good)
                .accessibilityLabel(level == "problem" ? "Problem" : level == "warning" ? "Warning" : "OK")
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: f["title"].s).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(f["detail"].strings.enumerated()), id: \.offset) { _, d in
                    Text(verbatim: d).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                let works = f["works"].arr.map(\.int)
                if !f["query"].s.isEmpty || !works.isEmpty || dig.hasPrefix("grep") || dig.hasPrefix("disk") {
                    HStack(spacing: 6) {
                        if !f["query"].s.isEmpty {
                            Button { runQuery(f["query"].s) } label: { Label("Run query", systemImage: "tablecells") }.help(f["query"].s)
                        }
                        ForEach(works, id: \.self) { w in Button("Work #\(w)") { openWork(w) }.help("Diagnosis, span waterfall and evidence of work #\(w)") }
                        if dig.hasPrefix("grep") { Button { open(.logs) } label: { Label("Logs", systemImage: "doc.text.magnifyingglass") } }
                        if dig.hasPrefix("disk") { Button { open(.disk) } label: { Label("Disk", systemImage: "internaldrive") } }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
