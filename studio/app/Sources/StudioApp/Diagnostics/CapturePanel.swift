// Run capture: opt a work item in, and explain a saved capture event by event.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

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
