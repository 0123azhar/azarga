// Diagnostics: the studio looking at itself. The live triage (what looks wrong, worst first, each with where to dig), one work
// item's diagnosis, span waterfall and evidence, a guarded read-only SQL console over the redacted database, the logs, what fills
// the disk, debug bundles (export, replay on the Sim provider, Perfetto and OpenTelemetry traces) and the environment.
// Data comes from StudioCore.Diag, RunDump and Replay; everything shown is redacted like the bundle.
@_spi(Internal) import SwilChainCore
import AppKit
import Combine
import StudioCore
import SwiftUI

private func copyText(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
private func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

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
        Picker("", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden()
    }
}

// MARK: - Triage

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

// MARK: - Work item

struct WorkPanel: View {
    @EnvironmentObject var store: Store
    @Binding var work: Int
    let openLog: (String) -> Void
    @State private var items: [JSON] = []
    @State private var d: JSON = [:]
    @State private var showTree = false
    @State private var capture = ""                   // the artifact the inspector shows

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card {
                HStack {
                    Picker("Work item", selection: $work) {
                        if work == 0 { Text("Choose a work item").tag(0) }
                        if work > 0, !items.contains(where: { $0["id"].int == work }) { Text("#\(work)").tag(work) }
                        ForEach(Array(items.enumerated()), id: \.offset) { _, w in
                            Text(verbatim: "#\(w["id"].int) · \(w["state"].s) · \(w["project"].s): \(w["title"].s.cut(60))").tag(w["id"].int)
                        }
                    }
                    .fixedSize()
                    Spacer()
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).help("Reload").disabled(work == 0)
                }
                if !d["error"].s.isEmpty { Text(d["error"].s).foregroundStyle(Theme.bad) }
                if work > 0, d["diagnose"].truthy { diagnosis(d["diagnose"]) }
            }
            if work > 0, d["diagnose"].truthy {
                Card(title: "Spans", component: "tracer") {
                    let spans = d["spans"].arr
                    if spans.isEmpty { Text("No spans recorded for this item yet.").foregroundStyle(Theme.muted) }
                    else {
                        Waterfall(spans: spans, captured: Set(d["captures"].arr.map { $0["step"].int })) { step in
                            if let c = d["captures"].arr.first(where: { $0["step"].int == step }) { capture = c["path"].s }
                        }
                    }
                }
            }
            CapturePanel(work: work, captures: d["captures"].arr, capturing: d["capturing"].truthy, path: $capture, reload: load)
            if work > 0, d["diagnose"].truthy { evidence }
        }
        .onAppear { loadItems(); load() }
        .onChange(of: work) { load() }
    }

    func diagnosis(_ g: JSON) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(g["verdict"].strings.enumerated()), id: \.offset) { _, v in
                Label { Text(verbatim: v).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: v.hasPrefix("STALL") ? "exclamationmark.octagon.fill" : "stethoscope").foregroundStyle(v.hasPrefix("STALL") ? Theme.bad : Theme.accent)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                fact("State", "\(g["state"].s) · attempts \(g["attempts"].int) · app \(g["app"].s) (\(g["app_state"].s))")
                fact("Waits for", firstNonEmpty(g["wait"].s, "-") + (g["not_before"].s == "-" ? "" : " · not before \(g["not_before"].s)"))
                fact("Scheduler", g["scheduler"].s)
                fact("Repo lease", g["repo_lease"].s)
                fact("Providers", g["providers"].obj.keys.sorted().map { p in "\(p) " + (g["providers"][p]["eligible"].truthy ? "ok" : g["providers"][p]["reason"].s) }.joined(separator: " · "))
                if !g["last_result"].s.isEmpty { fact("Last result", g["last_result"].s) }
            }
            .font(.callout)
            DisclosureGroup("Audit trail (\(g["trail"].arr.count))") {
                ForEach(Array(g["trail"].strings.enumerated()), id: \.offset) { _, t in
                    Text(verbatim: t).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.callout).foregroundStyle(Theme.text)
            HStack {
                Button { openLog("work:\(work)") } label: { Label("Activity log", systemImage: "doc.text") }
                Button { exportTrace() } label: { Label("Open in Perfetto", systemImage: "chart.bar.xaxis") }
                    .help("Writes this item's trace (Chrome trace for Perfetto, plus OTLP/JSON for OpenTelemetry and Jaeger), shows it in Finder and opens ui.perfetto.dev: drop the file there")
                Button { exportBundle() } label: { Label("Debug export", systemImage: "shippingbox") }
                    .help("A debug bundle that leads with this item: triage, redacted database, logs, traces and replay.sh")
                Spacer()
                Button { copyText(d["tree"].strings.joined(separator: "\n")) } label: { Image(systemName: "doc.on.doc") }.help("Copy the span tree as text")
            }
            .buttonStyle(Pill())
        }
    }

    func fact(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(Theme.muted)
            Text(verbatim: v).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder var evidence: some View {
        let ev = d["evidence"].arr
        if !ev.isEmpty {
            Card(title: "Evidence (\(ev.count))") {
                ForEach(Array(ev.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 8) {
                        Chip(text: e["result"].s, color: Color.result(e["result"].s))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(e["check_name"].s) · \(e["target"].s) · \(e["kind"].s)").foregroundStyle(Theme.text)
                            Text(verbatim: "\(e["at"].s) — \(e["summary"].s.cut(240))").font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if !e["log_path"].s.isEmpty { Button("Log") { openLog("evidence:\(e["id"].int)") }.buttonStyle(.bordered).controlSize(.small) }
                    }
                }
            }
        }
    }

    func loadItems() {
        store.fetch({ .array(try DB.q("SELECT id, project, state, title FROM work ORDER BY updated DESC LIMIT 60")) }) { items = $0.arr }
    }

    func load() {
        let id = work
        guard id > 0 else { d = [:]; return }
        store.fetch({
            ["diagnose": Diag.clean(try AppState.diagnose(id)), "spans": .array(try Diag.waterfall(id)), "tree": J(try Spans.tree(id).map(Diag.scrub)),
             "captures": .array(Captures.list(id)), "capturing": J(Captures.enabled(id)),
             "evidence": .array(try DB.q("SELECT id, datetime(ts,'unixepoch','localtime') AS at, kind, check_name, target, result, summary, log_path "
                                         + "FROM evidence WHERE work_id=? ORDER BY id DESC LIMIT 40", id).map { Diag.clean($0) })]
        }) { if id == work { d = $0 } }
    }

    func exportTrace() {
        let id = work
        store.act {
            let p = try Diag.exportTrace(id)
            DispatchQueue.main.async { reveal(p); NSWorkspace.shared.open(URL(string: "https://ui.perfetto.dev")!) }
            return ["ok": true, "message": J("Trace of work #\(id) written; drop \((p as NSString).lastPathComponent) onto Perfetto (the OTLP file is next to it)")]
        }
    }

    func exportBundle() {
        let id = work
        store.act {
            let b = try RunDump.make(id)
            DispatchQueue.main.async { copyText(RunDump.prompt(b)); reveal(b) }
            return ["ok": true, "message": J("Debug bundle for work #\(id) exported; prompt copied")]
        }
    }
}

/// Spans on one time axis, like a trace viewer: indented by depth, a bar per span coloured by state; hover for the details.
struct Waterfall: View {
    let spans: [JSON]
    /// Steps with a run capture; their agent spans (ref `step:<id>`) get a button that opens it.
    var captured: Set<Int> = []
    var openCapture: (Int) -> Void = { _ in }
    var body: some View {
        let total = max(0.001, spans.map { $0["start"].dbl + $0["dur"].dbl }.max() ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                legend("ok", Theme.good); legend("failed", Theme.bad); legend("running", Theme.accent); legend("waiting", Theme.warn)
                Spacer()
                Text(verbatim: "\(spans.count) spans · \(spanTime(total))").font(.caption).foregroundStyle(Theme.muted)
            }
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(Array(spans.enumerated()), id: \.offset) { _, s in row(s, total) }
            }
        }
    }

    func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 6); Text(t).font(.caption).foregroundStyle(Theme.muted) }
    }

    func color(_ state: String) -> Color { ["failed": Theme.bad, "open": Theme.accent, "waiting": Theme.warn][state] ?? Theme.good }

    func row(_ s: JSON, _ total: Double) -> some View {
        let label = String(repeating: "   ", count: min(s["depth"].int, 8)) + "\(s["kind"].s) \(s["name"].s)"
        var tip = "\(s["kind"].s) \(s["name"].s) — \(s["state"].s), \(spanTime(s["dur"].dbl)) from +\(spanTime(s["start"].dbl))"
        if !s["provider"].s.isEmpty { tip += "\n\(s["provider"].s) \(s["model"].s)" }
        if s["tokens"].int > 0 { tip += "\n\(s["tokens"].int) tokens" + (s["cost"].dbl > 0 ? String(format: ", $%.4f", s["cost"].dbl) : "") }
        if !s["error"].s.isEmpty { tip += "\n\(s["error"].s)" }
        return HStack(spacing: 8) {
            Text(verbatim: label).font(.caption.monospaced()).foregroundStyle(s["state"].s == "failed" ? Theme.bad : Theme.text)
                .lineLimit(1).truncationMode(.tail).frame(width: 250, alignment: .leading)
            GeometryReader { g in
                let x = min(g.size.width - 2, g.size.width * s["start"].dbl / total), w = max(2, g.size.width * s["dur"].dbl / total)
                RoundedRectangle(cornerRadius: 2).fill(color(s["state"].s)).frame(width: max(2, min(w, g.size.width - x)), height: 7).offset(x: max(0, x), y: 5)
            }
            .frame(height: 17)
            Text(spanTime(s["dur"].dbl)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 64, alignment: .trailing)
            if !captured.isEmpty {
                let step = s["ref"].s.hasPrefix("step:") ? Int(s["ref"].s.dropFirst(5)) ?? 0 : 0
                if captured.contains(step) {
                    Button { openCapture(step) } label: { Image(systemName: "point.3.connected.trianglepath.dotted") }
                        .buttonStyle(.borderless).help("Open this run's capture: why each event happened and what it cost").frame(width: 18)
                } else { Color.clear.frame(width: 18, height: 1) }
            }
        }
        .contentShape(Rectangle())
        .help(tip)
    }
}

// MARK: - Run capture

/// Opt a work item into SwilChain run capture, list its captured agent runs, run the offline build-log fixture (available from
/// the first launch, no work item or provider needed) and open any saved capture file in the inspector.
struct CapturePanel: View {
    @EnvironmentObject var store: Store
    let work: Int
    let captures: [JSON]
    let capturing: Bool
    @Binding var path: String
    let reload: () -> Void
    @State private var fixtures: [JSON] = []
    @State private var running = false

    var body: some View {
        Card(title: "Run capture") {
            Text("Records why each event of an agent run happened and what it cost (SwilChain capture): attempts, retry decisions, tool calls and the links between them. Opt in per work item; names are aliases and no prompt, argument or path is kept.")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if work > 0 {
                    Toggle("Capture this item's next agent runs", isOn: Binding(get: { capturing }, set: { on in
                        store.act({ try Captures.setEnabled(work, on); return ["ok": true, "message": J("Capture \(on ? "on" : "off") for work #\(work)")] }) { _ in reload() }
                    })).toggleStyle(.switch).controlSize(.small)
                }
                Spacer()
                Button { runFixture() } label: { Label(running ? "Running…" : "Run build-log fixture", systemImage: "testtube.2") }
                    .disabled(running).help("A fresh offline run of the shared build-log fixture (MockLLM, synthetic logs): A retries once, B succeeds first")
                Button { openFile() } label: { Label("Open capture file…", systemImage: "folder") }
            }
            .buttonStyle(Pill())
            ForEach(Array((captures + fixtures).enumerated()), id: \.offset) { _, c in
                let t = c["totals"], picked = c["path"].s == path
                Button { path = c["path"].s } label: {
                    HStack(spacing: 8) {
                        Image(systemName: c["ok"].truthy ? "checkmark.circle" : "xmark.octagon").foregroundStyle(c["ok"].truthy ? Theme.good : Theme.bad)
                        Text(verbatim: c["fixture"].s.isEmpty ? "step \(c["step"].int) · \(c["node"].s) · \(c["provider"].s)" : "fixture \(c["fixture"].s)")
                            .foregroundStyle(Theme.text)
                        Text(verbatim: "\(c["events"].int) events · \(t["backend_retries"].int) backend retries · \(t["tool_executions"].int) tool executions, \(t["tool_retries"].int) retries"
                             + (c["findings"].strings.isEmpty ? "" : " · " + c["findings"].strings.joined(separator: ", ")))
                            .font(.caption).foregroundStyle(Theme.muted)
                        Spacer()
                        Text(fmtTime(c["saved"].dbl, "MM-dd HH:mm:ss")).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 3).padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(picked ? Theme.accent.opacity(0.15) : .clear))
                }
                .buttonStyle(.plain)
            }
            if !path.isEmpty { CaptureInspector(path: path, close: { path = "" }) }
        }
        .onAppear(perform: loadFixtures)
    }

    func loadFixtures() { store.fetch({ .array(Array(Captures.fixtures().prefix(3))) }) { fixtures = $0.arr } }

    func runFixture() {
        running = true
        store.fetch({ try CaptureLab.shared.run() }) { r in
            running = false
            if !r["error"].s.isEmpty { store.message = r["error"].s; store.sticky = true }
            if !r["path"].s.isEmpty { path = r["path"].s }
            loadFixtures()
        }
    }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        panel.prompt = "Open capture"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = url.path
    }
}

/// One saved capture: its events by id, and for the selected event why it ran (immediate causes, the chain to a root or to a
/// link the provider never gave), what followed, its cost and findings. Export writes the same versioned SwilChain JSON.
struct CaptureInspector: View {
    @EnvironmentObject var store: Store
    let path: String
    let close: () -> Void
    @State private var data: JSON = [:]
    @State private var selected = 0
    @State private var why: JSON = [:]

    var body: some View {
        let sum = data["summary"], t = sum["totals"]
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Theme.line)
            if !data["error"].s.isEmpty { Text(verbatim: data["error"].s).foregroundStyle(Theme.bad) }
            HStack(spacing: 8) {
                Text(verbatim: "\(sum["scenario"].str ?? "capture") · format v\(sum["format_version"].int) · \(sum["events"].int) events").font(.headline).foregroundStyle(Theme.text)
                if sum["open"].truthy { Chip(text: "still recording", color: Theme.warn) }
                Spacer()
                Button { export() } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    .help("Save this capture as versioned SwilChain JSON (safe by default) for a Swift test")
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "folder") }.help("Show the file in Finder")
                Button { close() } label: { Image(systemName: "xmark") }.help("Close the inspector")
            }
            .buttonStyle(Pill())
            Text(verbatim: "\(t["model_responses"].int) model responses · \(t["tool_requests"].int) tool requests · \(t["tool_executions"].int) tool executions · "
                 + "\(t["tool_retries"].int) tool retries · \(t["backend_retries"].int) backend run retries · \(t["tool_results"].int) results")
                .font(.caption).foregroundStyle(Theme.muted)
            ForEach(Array(sum["findings"].arr.enumerated()), id: \.offset) { _, f in
                Label { Text(verbatim: f["text"].s).font(.caption.monospaced()) } icon: {
                    Image(systemName: f["severity"].s == "info" ? "info.circle" : "exclamationmark.triangle").foregroundStyle(f["severity"].s == "info" ? Theme.accent : Theme.warn)
                }
            }
            if sum["scenario"].s == "build-log" { testCommand }
            HStack(alignment: .top, spacing: 14) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) { ForEach(Array(data["rows"].arr.enumerated()), id: \.offset) { _, r in row(r) } }
                }
                .frame(width: 430, height: 340)
                detail.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear(perform: load)
        .onChange(of: path) { selected = 0; why = [:]; load() }
    }

    func row(_ r: JSON) -> some View {
        let id = r["id"].int
        var text = "\(r["label"].s)  \(r["kind"].s)"
        if !r["name"].s.isEmpty { text += "  \(r["name"].s)" }
        if r["attempt"].int > 0 { text += "  #\(r["attempt"].int)" }
        if let ms = r["dur_ms"].optDbl { text += "  " + spanTime(ms / 1000) }
        if !r["outcome"].s.isEmpty { text += "  \(r["outcome"].s)" }
        return Button { selected = id; explain() } label: {
            HStack(spacing: 4) {
                Text(verbatim: text).font(.caption.monospaced()).foregroundStyle(r["outcome"].s == "failed" || r["outcome"].s == "retryable" ? Theme.warn : Theme.text).lineLimit(1)
                if r["unknown"].truthy { Image(systemName: "questionmark.circle").foregroundStyle(Theme.warn).help("A link the provider did not give: shown as unknown") }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(id == selected ? Theme.accent.opacity(0.18) : .clear))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder var detail: some View {
        if selected == 0 { Text("Select an event, then ask why it ran.").foregroundStyle(Theme.muted) }
        else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: "e\(selected) \(why["subject"]["kind"].s)").font(.headline.monospaced()).foregroundStyle(Theme.text)
                    Spacer()
                    Button { explain() } label: { Label("Why did this run?", systemImage: "questionmark.bubble") }.buttonStyle(Pill())
                }
                if !why.obj.isEmpty {
                    section("Immediate causes", why["causes"].arr) { c in "\(c["relation"].s) → " + (c["known"].truthy ? "\(c["label"].s) \(c["kind"].s) \(c["name"].s)" : "unknown (the provider did not say)") }
                    section("Chain, nearest first", why["chain"].arr) { c in "← \(c["via"].s) \(c["label"].s) \(c["kind"].s) \(c["name"].s)" }
                    Text(verbatim: "Ends: \(why["end"].s)").font(.caption.monospaced()).foregroundStyle(why["end"].s.hasPrefix("unknown") ? Theme.warn : Theme.muted)
                    section("Led to", Array(why["successors"].arr.prefix(12))) { c in "→ \(c["label"].s) \(c["kind"].s) \(c["name"].s)" }
                    let c = why["cost"]
                    Text(verbatim: "Cost: " + c["text"].s).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(why["findings"].arr.enumerated()), id: \.offset) { _, f in
                        Text(verbatim: f["text"].s).font(.caption.monospaced()).foregroundStyle(Theme.warn)
                    }
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(why["text"].s, forType: .string) } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(.bordered).controlSize(.small).help(why["text"].s)
                }
            }
        }
    }

    func section(_ title: String, _ items: [JSON], _ line: @escaping (JSON) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            if items.isEmpty { Text("none").font(.caption).foregroundStyle(Theme.muted) }
            ForEach(Array(items.enumerated()), id: \.offset) { _, c in
                Button { if c["id"].int > 0 { selected = c["id"].int; explain() } } label: {
                    Text(verbatim: line(c)).font(.caption.monospaced()).foregroundStyle(c["id"].isNull ? Theme.warn : Theme.text).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    var testCommand: some View {
        let cmd = Captures.testCommand(path)
        return HStack(spacing: 6) {
            Image(systemName: "checkmark.seal").foregroundStyle(Theme.accent)
            Text(verbatim: "Regression test: CaptureDiagnosticsTests/testExportedBuildLogCapture in \(cmd.dir)").font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
            Spacer()
            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(cmd.command, forType: .string) } label: { Label("Copy test command", systemImage: "terminal") }
                .buttonStyle(.bordered).controlSize(.small).help(cmd.command)
        }
    }

    func load() {
        let p = path
        store.fetch({ let a = try Captures.load(p); return ["summary": CaptureInspect.summary(a), "rows": .array(CaptureInspect.rows(a))] }) { if p == path { data = $0 } }
    }

    func explain() {
        let p = path, id = selected
        store.fetch({ CaptureInspect.explain(try Captures.load(p), id) }) { if p == path && id == selected { why = $0 } }
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = (path as NSString).lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let p = path
        store.act { try Captures.export(p, to: url.path); return ["ok": true, "message": J("Capture exported to \(url.path)")] }
    }
}

// MARK: - SQL console

struct SQLPanel: View {
    @EnvironmentObject var store: Store
    @Binding var query: String
    let runs: Int
    @State private var cols: [String] = []
    @State private var rows: [[String]] = []
    @State private var more = false
    @State private var offset = 0
    @State private var error = ""
    @State private var tables: [JSON] = []
    @State private var busy = false
    static let page = 100
    static let examples: [(String, String)] = [
        ("Failures in 7 days by step and provider", "SELECT kind, name, provider, COUNT(*) AS n FROM spans WHERE ok=0 AND ended IS NOT NULL AND started>=unixepoch('now','-7 days') GROUP BY 1, 2, 3 ORDER BY n DESC"),
        ("Open failure records", "SELECT id, datetime(ts,'unixepoch','localtime') AS at, work_id, check_name, symptoms, next_action FROM failures WHERE state='open' ORDER BY id DESC"),
        ("Latest audit events", "SELECT seq, datetime(ts,'unixepoch','localtime') AS at, actor, event, work_id, data FROM audit ORDER BY seq DESC LIMIT 200"),
        ("Step runs", "SELECT id, work_id, node, role, provider, model, state, datetime(started,'unixepoch','localtime') AS at, ROUND(ended-started) AS secs FROM steps ORDER BY id DESC LIMIT 100"),
        ("Routing decisions", "SELECT work_id, node, specialist, provider, model, reason, outcome FROM routing ORDER BY id DESC LIMIT 100"),
        ("Tokens and cost per day", "SELECT date(started,'unixepoch','localtime') AS day, SUM(input) AS input, SUM(cached) AS cached, SUM(output) AS output, ROUND(SUM(cost_usd),2) AS cost FROM spans WHERE kind='agent' GROUP BY 1 ORDER BY 1 DESC LIMIT 30"),
        ("Spans still open", "SELECT id, work_id, kind, name, datetime(started,'unixepoch','localtime') AS since FROM spans WHERE ended IS NULL ORDER BY id DESC"),
    ]

    var body: some View {
        Card {
            HStack {
                Text("Read-only SQL").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Menu("Tables") {
                    ForEach(Array(tables.enumerated()), id: \.offset) { _, t in
                        Button("\(t["name"].s) (\(t["rows"].int))") { query = "SELECT * FROM \"\(t["name"].s)\" ORDER BY rowid DESC LIMIT 100"; run(0) }
                    }
                }
                .fixedSize()
                Menu("Examples") { ForEach(Self.examples, id: \.0) { e in Button(e.0) { query = e.1; run(0) } } }.fixedSize()
            }
            Text("One SELECT, WITH or read-only PRAGMA on a separate read-only connection: writes, settings and ATTACH are refused, it stops after 5 s, and secrets show as <redacted>. Times are Unix seconds: datetime(ts,'unixepoch','localtime').")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $query)
                .font(.callout.monospaced()).scrollContentBackground(.hidden).frame(minHeight: 64, maxHeight: 140)
                .padding(6).background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
            HStack {
                Button { run(0) } label: { Label("Run", systemImage: "play.fill") }.buttonStyle(Pill(primary: true)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(query.trimmed.isEmpty || busy).help("Run (⌘↩)")
                if busy { ProgressView().controlSize(.small) }
                if !rows.isEmpty { Text(verbatim: "rows \(offset + 1)–\(offset + rows.count)\(more ? "+" : "")").font(.callout).foregroundStyle(Theme.muted) }
                Spacer()
                if offset > 0 { Button("Previous") { run(max(0, offset - Self.page)) }.buttonStyle(Pill()) }
                if more { Button("Next \(Self.page)") { run(offset + rows.count) }.buttonStyle(Pill()) }
                Button { copyText(([cols] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n")) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(Pill()).disabled(rows.isEmpty).help("Copy the rows as tab-separated text")
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(Theme.bad).textSelection(.enabled) }
            if !cols.isEmpty { result }
        }
        .onAppear {
            store.fetch({ .array(try Diag.tables().map { ["name": J($0.name), "rows": J($0.rows)] }) }) { tables = $0.arr }
            run(0)
        }
        .onChange(of: runs) { run(0) }
    }

    var result: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { ForEach(Array(cols.enumerated()), id: \.offset) { _, c in Text(verbatim: c).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted) } }
                Divider().overlay(Theme.line)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        ForEach(Array(r.enumerated()), id: \.offset) { _, v in
                            Text(verbatim: v).font(.caption.monospaced()).foregroundStyle(v == "NULL" ? Theme.muted : Theme.text)
                                .lineLimit(2).frame(maxWidth: 360, alignment: .leading).textSelection(.enabled).help(v.count > 60 ? v : "")
                        }
                    }
                }
            }
            .padding(.bottom, 6)
        }
    }

    func run(_ from: Int) {
        let q = query
        guard !q.trimmed.isEmpty else { return }
        busy = true
        store.fetch({
            let t = try Diag.table(q, offset: from, limit: Self.page, width: 2000)
            return ["cols": J(t.cols), "rows": .array(t.rows.map { J($0) }), "more": .bool(t.more)]
        }) { r in
            busy = false
            error = r["error"].s
            if error.isEmpty { cols = r["cols"].strings; rows = r["rows"].arr.map(\.strings); more = r["more"].truthy; offset = from }
        }
    }
}

// MARK: - Logs

struct LogPanel: View {
    @EnvironmentObject var store: Store
    @Binding var file: String
    @State private var logs: [JSON] = []
    @State private var filter = ""
    @State private var lines: [JSON] = []
    @State private var info = ""
    @State private var error = ""

    var body: some View {
        Card {
            HStack {
                Picker("Log", selection: $file) {
                    if file.isEmpty { Text("Choose a log").tag("") }
                    if !file.isEmpty, !logs.contains(where: { $0["name"].s == file }) { Text(file).tag(file) }
                    ForEach(Array(logs.enumerated()), id: \.offset) { _, l in Text(verbatim: "\(l["name"].s) · \(l["kb"].int) KB · \(l["at"].s)").tag(l["name"].s) }
                }
                .fixedSize()
                Spacer()
                Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).help("Reload").disabled(file.isEmpty)
                Button { if let p = try? Diag.logFile(file) { reveal(p) } } label: { Image(systemName: "folder") }
                    .buttonStyle(Pill()).help("Show the file in Finder (the file itself is not redacted)").disabled(file.isEmpty)
            }
            HStack {
                TextField("Filter: a regular expression, e.g. error|fail", text: $filter).textFieldStyle(.roundedBorder).onSubmit(load)
                Button("Errors") { filter = "error|fail|fatal|panic|exception|⚠"; load() }.buttonStyle(Pill())
                if !filter.isEmpty { Button("Clear") { filter = ""; load() }.buttonStyle(Pill()) }
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(Theme.bad) }
            if !info.isEmpty { Text(verbatim: info).font(.caption).foregroundStyle(Theme.muted) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                            HStack(alignment: .top, spacing: 10) {
                                Text(verbatim: "\(l["n"].int)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 52, alignment: .trailing)
                                Text(verbatim: l["text"].s).font(.caption.monospaced()).foregroundStyle(Self.bad(l["text"].s) ? Theme.bad : Theme.text)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(i)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 440)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg.opacity(0.6)))
                .onChange(of: lines.count) { if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
        .onAppear {
            store.fetch({ .array(Diag.logNames().map { ["name": J($0.name), "kb": J($0.bytes >> 10), "at": J(fmtTime($0.at, "MM-dd HH:mm"))] }) }) { logs = $0.arr }
            load()
        }
        .onChange(of: file) { load() }
    }

    static func bad(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("error") || l.contains("fail") || l.contains("fatal") || l.contains("⚠") || l.contains("✗")
    }

    func load() {
        let f = file, q = filter
        guard !f.isEmpty else { lines = []; info = ""; return }
        store.fetch({
            let r = try Diag.logLines(f, filter: q, last: 1000)
            return ["lines": .array(r.lines.map { ["n": J($0.n), "text": J($0.text)] }), "total": J(r.total), "matched": J(r.matched), "partial": .bool(r.partial)]
        }) { r in
            error = r["error"].s
            lines = r["lines"].arr
            let shown = lines.count, total = r["total"].int
            info = error.isEmpty ? (q.trimmed.isEmpty ? "the last \(shown) of \(total) lines" : "\(r["matched"].int) of \(total) lines match; the last \(shown) shown")
                + (r["partial"].truthy ? " (the log's last 8 MB)" : "") + "; secrets redacted" : ""
        }
    }
}

// MARK: - Disk

struct DiskPanel: View {
    @EnvironmentObject var store: Store
    @State private var d: JSON = [:]
    @State private var loading = false
    @State private var confirmClear = false

    var body: some View {
        Card {
            HStack {
                Text(d.truthy ? "\(d["free_gb"].int) GB free" : "Measuring…").font(.title3.weight(.semibold))
                    .foregroundStyle(d["free_gb"].int < 5 && d.truthy ? Theme.bad : d["free_gb"].int < 20 && d.truthy ? Theme.warn : Theme.text)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { load() } label: { Label("Measure", systemImage: "arrow.clockwise") }.buttonStyle(Pill()).disabled(loading)
            }
            Text("The studio keeps test result bundles for unfinished work (its newest 3) and for 2 days after work ends, tidying every hour. Build caches speed up the next build; clearing them is safe but that build is slower once. Folders outside the studio are only shown.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(d["rows"].arr.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        Text(verbatim: Self.size(r["mb"].int)).font(.callout.monospacedDigit()).foregroundStyle(Theme.text).gridColumnAlignment(.trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(verbatim: r["name"].s).foregroundStyle(Theme.text)
                                if !r["studio"].truthy { Chip(text: "outside the studio") }
                            }
                            Text(verbatim: r["what"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Button { reveal(r["path"].s) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help(r["path"].s)
                    }
                }
            }
            HStack {
                Button { tidy() } label: { Label("Tidy test results now", systemImage: "sparkles") }.buttonStyle(Pill())
                Button(role: .destructive) { confirmClear = true } label: { Label("Clear build caches…", systemImage: "trash") }.buttonStyle(Pill())
            }
        }
        .onAppear { if !d.truthy { load() } }
        .confirmationDialog("Clear the studio's build caches?", isPresented: $confirmClear) {
            Button("Clear build caches", role: .destructive) {
                store.act({ ["ok": true, "message": J("Build caches cleared: \(Self.size(try Diag.clearBuildCaches() >> 20)) freed")] }) { _ in load() }
            }
        } message: {
            Text("Each app's next build recompiles from scratch, once. Xcode's own caches outside the studio are not touched.")
        }
    }

    static func size(_ mb: Int) -> String { mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB" }

    func load() {
        loading = true
        store.background({ Diag.disk() }) { d = $0; loading = false }
    }

    func tidy() {
        store.act({ ["ok": true, "message": J("Test results tidied: \(Self.size(Diag.tidyArtifacts(force: true) >> 20)) freed")] }) { _ in load() }
    }
}

// MARK: - Debug bundles and replay

struct BundlePanel: View {
    @EnvironmentObject var store: Store
    let work: Int
    @State private var list: [JSON] = []
    @State private var pick: [String: Int] = [:]
    @State private var fromStart = false
    @State private var replaying = ""
    @State private var output: [String: [String]] = [:]
    @State private var confirmDelete: JSON?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card {
                Text("Debug bundles").font(.headline).foregroundStyle(Theme.text)
                Text("Everything an outside AI agent needs in one folder: the triage, the whole database as a redacted SQLite snapshot with schema.md, logs, traces for Perfetto and OpenTelemetry, the environment and replay.sh. The newest 10 are kept.")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button { export(nil) } label: { Label("Export now", systemImage: "shippingbox") }.buttonStyle(Pill(primary: true))
                    if work > 0 { Button("Export for work #\(work)") { export(work) }.buttonStyle(Pill()) }
                    Spacer()
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).help("Reload")
                }
            }
            if list.isEmpty { Card { Text("No debug bundles yet.").foregroundStyle(Theme.muted) } }
            ForEach(Array(list.enumerated()), id: \.offset) { _, b in bundle(b) }
        }
        .onAppear(perform: load)
        .confirmationDialog("Delete this debug bundle?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let p = confirmDelete?["path"].s { store.act({ try RunDump.remove(p); return ["ok": true, "message": "Debug bundle deleted"] }) { _ in load() } }
            }
        }
    }

    func bundle(_ b: JSON) -> some View {
        let path = b["path"].s, works = b["works"].arr.map(\.int)
        return Card {
            HStack(spacing: 8) {
                Text(fmtTime(b["at"].dbl, "MMM d, HH:mm")).font(.headline).foregroundStyle(Theme.text)
                Chip(text: "\(b["problems"].int) problem\(b["problems"].int == 1 ? "" : "s")", color: b["problems"].int > 0 ? Theme.bad : Theme.good)
                if b["warnings"].int > 0 { Chip(text: "\(b["warnings"].int) warning\(b["warnings"].int == 1 ? "" : "s")", color: Theme.warn) }
                Chip(text: DiskPanel.size(b["mb"].int))
                Spacer()
                Button { reveal(path) } label: { Image(systemName: "folder") }.help("Show in Finder")
                Button { copyText(RunDump.prompt(path)); store.message = "Prompt copied: paste it into Claude Code or Codex in the game-producer repo" } label: { Image(systemName: "text.bubble") }
                    .help("Copy a prompt for an outside agent")
                Menu {
                    Button("Open README.md") { NSWorkspace.shared.open(URL(fileURLWithPath: Files.join(path, "README.md"))) }
                    Button("Open trace.json in Perfetto") { reveal(Files.join(path, "trace.json")); NSWorkspace.shared.open(URL(string: "https://ui.perfetto.dev")!) }
                    Button("Show otlp.json (OpenTelemetry)") { reveal(Files.join(path, "otlp.json")) }
                    Button("Show env.json") { reveal(Files.join(path, "env.json")) }
                    Divider()
                    Button("Delete…", role: .destructive) { confirmDelete = b }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize()
            }
            .buttonStyle(.borderless)
            Text(verbatim: b["name"].s).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
            if !works.isEmpty {
                Divider().overlay(Theme.line)
                HStack {
                    Text("Replay").foregroundStyle(Theme.text)
                    Picker("", selection: Binding(get: { pick[path] ?? works[0] }, set: { pick[path] = $0 })) {
                        ForEach(works, id: \.self) { Text("work #\($0)").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Toggle("From the start", isOn: $fromStart).toggleStyle(.checkbox)
                    Spacer()
                    if replaying == path { ProgressView().controlSize(.small) }
                    Button { replay(path, pick[path] ?? works[0]) } label: { Label("Replay", systemImage: "play.circle") }
                        .buttonStyle(Pill()).disabled(!replaying.isEmpty)
                        .help("Reruns the item from this snapshot on the simulated provider in a scratch folder inside the bundle: no tokens, your data and repos untouched")
                }
                ForEach(Array((output[path] ?? []).enumerated()), id: \.offset) { i, l in
                    Text(verbatim: l).font(.caption.monospaced()).foregroundStyle(i == 0 ? (l.hasPrefix("OK") ? Theme.good : Theme.bad) : Theme.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    func load() { store.background({ .array(RunDump.bundles()) }) { list = $0.arr } }

    func export(_ focus: Int?) {
        store.message = "Exporting a debug bundle…"
        store.act({
            let b = try RunDump.make(focus)
            DispatchQueue.main.async { copyText(RunDump.prompt(b)); reveal(b) }
            let problems = RunDump.summary(b).filter { $0.hasPrefix("✗") }.count
            return ["ok": true, "message": J("Debug bundle exported (\(problems) problem\(problems == 1 ? "" : "s")); prompt copied")]
        }) { _ in load() }
    }

    func replay(_ path: String, _ id: Int) {
        replaying = path
        output[path] = ["Replaying work #\(id) on the simulated provider…"]
        let start = fromStart
        store.background({ let r = Replay.launch(bundle: path, work: id, fromStart: start); return J(r.lines) }) { r in
            output[path] = r["error"].s.isEmpty ? r.strings : ["FAIL: \(r["error"].s)"]
            replaying = ""
            load()
        }
    }
}

// MARK: - Environment

struct EnvPanel: View {
    @EnvironmentObject var store: Store
    @State private var env: JSON = [:]
    @State private var loading = false

    var body: some View {
        Card {
            HStack {
                Text("Environment").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { load() } label: { Label("Check again", systemImage: "arrow.clockwise") }.buttonStyle(Pill()).disabled(loading)
                Button { copyText(env.dump(indent: 2)) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(Pill()).disabled(!env.truthy)
                    .help("Copy as JSON (the environment variables are redacted)")
            }
            Text("What a run depends on, to reproduce it elsewhere: the same facts as a debug bundle's env.json.").font(.caption).foregroundStyle(Theme.muted)
            if env.truthy {
                let s = env["studio"], o = env["os"], t = env["toolchain"]
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    row("Studio", "\(s["commit"].s) · plugin \(s["plugin_version"].s)")
                    row("Command", s["cli"].s)
                    row("Data", "\(s["home"].s) · database \(s["database_mb"].int) MB")
                    row("macOS", "\(o["sw_vers"].s)")
                    row("Mac", "\(o["model"].s) · \(o["cpus"].int) CPUs · \(o["memory_gb"].int) GB · up \(o["uptime_h"].int) h")
                    row("Xcode", "\(t["xcode"].s) (\(t["xcode_path"].s))")
                    row("Swift", t["swift"].s)
                    row("Tools", "\(t["git"].s) · \(t["python3"].s) · \(t["gh"].s)")
                    ForEach(env["providers"].obj.keys.sorted(), id: \.self) { p in
                        let v = env["providers"][p]
                        row(p.capitalized, v["simulated"].truthy ? "simulated" : "\(firstNonEmpty(v["version"].s, "not found")) · \(firstNonEmpty(v["binary"].s, "no binary"))")
                    }
                    row("Disk", "\(env["disk"]["free_gb"].int) GB free")
                    row("Locale", "\(o["time_zone"].s) · \(o["locale"].s)")
                }
                .font(.callout)
            }
        }
        .onAppear { if !env.truthy { load() } }
    }

    func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(Theme.muted)
            Text(verbatim: v).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    func load() {
        loading = true
        store.background({ Diag.env() }) { env = $0; loading = false }
    }
}
