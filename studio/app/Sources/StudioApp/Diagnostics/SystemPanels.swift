// What fills the disk, debug bundles and their replays, and the environment.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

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
