// One work item: why it is or is not running, its span waterfall and its evidence.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

struct WorkPanel: View {
    @EnvironmentObject var store: Store
    @Binding var work: Int
    let openLog: (String) -> Void
    @State private var items: [JSON] = []
    @State private var d: JSON = [:]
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
                    .frame(maxWidth: 560, alignment: .leading)
                    Spacer(minLength: 8)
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
                        Waterfall(spans: spans, count: d["span_count"].int, captured: Set(d["captures"].arr.map { $0["step"].int })) { step in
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
                fact("State", "\(g["state"].s)" + (g["attempts"].int > 0 ? " · attempt \(g["attempts"].int + 1)" : "") + " · app \(g["app"].s) (\(g["app_state"].s))")
                let wait = [g["wait"].s, g["not_before"].s == "-" ? "" : "not before \(g["not_before"].s)"].filter { !$0.isEmpty && $0 != "-" }.joined(separator: " · ")
                if !wait.isEmpty { fact("Waits for", wait) }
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
        store.fetch({ .array(try DB.q("SELECT id, project, state, title FROM work ORDER BY updated DESC LIMIT 60")) }) { items = $0.arr; if work == 0, let first = items.first { work = first["id"].int } }
    }

    func load() {
        let id = work
        guard id > 0 else { d = [:]; return }
        store.fetch({
            ["diagnose": Diag.clean(try AppState.diagnose(id)), "spans": .array(try Diag.waterfall(id)), "span_count": .int(try DB.one("SELECT COUNT(*) n FROM spans WHERE work_id=?", id)?["n"].int ?? 0), "tree": J(try Spans.tree(id).map(Diag.scrub)),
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
    /// How many there are: a very long item leaves some of its good tool calls out.
    var count = 0
    /// Steps with a run capture; their agent spans (ref `step:<id>`) get a button that opens it.
    var captured: Set<Int> = []
    var openCapture: (Int) -> Void = { _ in }
    enum Part: String, CaseIterable { case all = "Everything", steps = "Steps and agents", failed = "Failures" }
    @State private var part = Part.all

    /// A long item has hundreds of tool calls. Failures come with the steps and agents they happened in, so that each still has its place.
    private var shown: [JSON] {
        switch part {
        case .all: return spans
        case .steps: return spans.filter { $0["kind"].s != "tool" }
        case .failed:
            var keep: [JSON] = [], above: [JSON] = []
            for s in spans {
                above = above.filter { $0["depth"].int < s["depth"].int }
                if s["state"].s == "failed" { keep += above + [s]; above = [] } else { above.append(s) }
            }
            return keep
        }
    }

    var body: some View {
        let failed = spans.filter { $0["state"].s == "failed" }.count
        let total = max(0.001, spans.map { $0["start"].dbl + $0["dur"].dbl }.max() ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                legend("ok", Theme.good); legend("failed", Theme.bad); legend("running", Theme.accent); legend("waiting", Theme.warn)
                Spacer()
                Picker("Show", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0 == .failed ? "Failures (\(failed))" : $0.rawValue).tag($0) } }.labelsHidden().fixedSize()
                Text(verbatim: "\(count > spans.count ? "\(spans.count) of \(count)" : "\(spans.count)") spans · \(spanTime(total))")
                    .help(count > spans.count ? "Left out: tool calls that went well. Open in Perfetto has them all." : "").font(.caption).foregroundStyle(Theme.muted)
            }
            if shown.isEmpty { Text("Nothing failed.").font(.callout).foregroundStyle(Theme.muted) }
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, s in row(s, total) }
            }
        }
    }

    func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 6); Text(t).font(.caption).foregroundStyle(Theme.muted) }
    }

    func color(_ state: String) -> Color { ["failed": Theme.bad, "open": Theme.accent, "waiting": Theme.warn][state] ?? Theme.good }

    func row(_ s: JSON, _ total: Double) -> some View {
        let label = String(repeating: "   ", count: min(s["depth"].int, 8)) + (s["kind"].s == "tool" ? "" : s["kind"].s + " ") + Patterns.bare(s["name"].s)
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
