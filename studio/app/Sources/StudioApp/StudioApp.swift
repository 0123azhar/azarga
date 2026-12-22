// Game Studio: the owner's window onto the studio, laid out like an AI-studio workspace: a navigation rail (home, each app,
// usage), a centre workspace with a prompt-style composer for new work, and a "Run settings" panel for providers, models and
// effort. All data and actions come from StudioCore.AppState (see Store.swift).
@_spi(Internal) import SwilChainCore
import AppKit
import Combine
import StudioCore
import SwiftUI
import UniformTypeIdentifiers
import Combine

// MARK: - Theme

enum Theme {
    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    static let bg = rgb(0x131314)          // window
    static let rail = rgb(0x1B1C1D)        // sidebar and settings panel
    static let surface = rgb(0x1E1F20)     // cards
    static let raised = rgb(0x282A2C)      // inputs, chips, hover
    static let line = Color.white.opacity(0.08)
    static let text = rgb(0xE3E3E3)
    static let muted = rgb(0x9AA0A6)
    static let accent = rgb(0x8AB4F8)
    static let accentInk = rgb(0x062E6F)
    static let prominent = rgb(0x3B78E7)    // tint of the main glass button (white text stays legible)
    static let good = rgb(0x81C995), bad = rgb(0xF28B82), warn = rgb(0xFDD663)
}

extension Color {
    static func result(_ r: String) -> Color {
        switch r {
        case "pass", "done": return Theme.good
        case "fail", "cur stuck": return Theme.bad
        case "partial", "cur": return Theme.warn
        default: return Theme.muted
        }
    }
}

/// A card. `component` (a Components id) tags it with where it comes from: its origin colour on the border and a tag in the corner.
struct Card<Content: View>: View {
    var title = ""
    var component: String? = nil
    @ViewBuilder var content: Content
    @AppStorage(Origins.key) private var originsShown = true
    var body: some View {
        let origin = originsShown ? component.flatMap(Components.get)?.origin : nil
        VStack(alignment: .leading, spacing: 10) {
            if !title.isEmpty || origin != nil {
                HStack(alignment: .firstTextBaseline) {
                    if !title.isEmpty { Text(title).font(.headline).foregroundStyle(Theme.text) }
                    Spacer(minLength: 8)
                    if origin != nil, let component { ComponentTag(id: component) }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(origin?.color.opacity(0.75) ?? Theme.line, lineWidth: origin == nil ? 1 : 2))
    }
}

struct Chip: View {
    let text: String
    var color = Theme.muted
    var filled = false
    var body: some View {
        Text(text).font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(filled ? Theme.text : color)
            .background(Capsule().fill(color.opacity(filled ? 0.28 : 0.12)))
            .fixedSize()
    }
}

/// A menu that shows the current value and calls back with the new one. "" is shown as `none`.
struct Choice: View {
    let label: String, value: String, options: [String]
    var none = "default"
    var names: [String: String] = [:]                       // optional display names for values
    let set: (String) -> Void
    var body: some View {
        Picker(label, selection: Binding(get: { value }, set: { if $0 != value { set($0) } })) {
            ForEach(options.contains(value) ? options : [value] + options, id: \.self) { Text($0.isEmpty ? none : names[$0] ?? $0).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// A labelled setting row, as in a run-settings panel: small muted label on the left, control on the right.
struct Setting<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control
    var body: some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            control
        }
    }
}

// MARK: - Navigation rail

enum Page: Hashable { case home, usage, specialists, remote, chat, security, agent, restorePoints, knowledge, diagnostics, guide, components, app(String)

    var title: String {
        switch self {
        case .home, .app: return "Home"
        case .usage: return "Usage"
        case .specialists: return "Specialists"
        case .remote: return "Remote access"
        case .chat: return "Phone chat"
        case .security: return "Privacy & Security"
        case .agent: return "Studio agent"
        case .restorePoints: return "Restore points"
        case .knowledge: return "Knowledge"
        case .diagnostics: return "Diagnostics"
        case .guide: return "Guide"
        case .components: return "Components"
        }
    }

    /// The page's id in the Components catalogue (`Component.pages`).
    var id: String {
        switch self {
        case .home: return "home"
        case .app: return "app"
        case .usage: return "usage"
        case .specialists: return "specialists"
        case .remote: return "remote"
        case .chat: return "chat"
        case .security: return "security"
        case .agent: return "agent"
        case .restorePoints: return "restore"
        case .knowledge: return "knowledge"
        case .diagnostics: return "diagnostics"
        case .guide: return "guide"
        case .components: return "components"
        }
    }

    /// The screen a guide entry opens ("app" = the first app, since the entry is not about one in particular).
    static func named(_ id: String, firstApp: String?) -> Page {
        switch id {
        case "usage": return .usage
        case "specialists": return .specialists
        case "remote": return .remote
        case "chat": return .chat
        case "security": return .security
        case "agent": return .agent
        case "restore": return .restorePoints
        case "knowledge": return .knowledge
        case "diagnostics": return .diagnostics
        case "guide": return .guide
        case "components": return .components
        case "app": return firstApp.map { .app($0) } ?? .home
        default: return .home
        }
    }
}

/// The window's sidebar: a standard source list (Liquid Glass on macOS 26, the system sidebar material before), resizable.
struct Rail: View {
    @EnvironmentObject var store: Store
    @Binding var page: Page
    var body: some View {
        let s = store.state
        List(selection: Binding<Page?>(get: { page }, set: { if let p = $0 { page = p } })) {
            RailRow(title: "Home", icon: "house", page: "home").badge(store.decisions.count).tag(Page.home)
            Section {
                ForEach(Array(s["apps"].arr.enumerated()), id: \.offset) { _, a in
                    RailRow(title: a["name"].s, icon: a["state"].s == "active" ? "app.badge" : "pause.circle", page: "app").tag(Page.app(a["slug"].s))
                }
            } header: {
                HStack {
                    Text("Apps")
                    Spacer()
                    Button { store.newApp = true } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("Add app")
                }
            }
            Section("Studio") {
                RailRow(title: "Studio agent", icon: "sparkles", page: "agent").tag(Page.agent)
                RailRow(title: "Specialists", icon: "person.2.badge.gearshape", page: "specialists").tag(Page.specialists)
                RailRow(title: "Restore points", icon: "arrow.counterclockwise", page: "restore").tag(Page.restorePoints)
                RailRow(title: "Phone chat", icon: "message", page: "chat").tag(Page.chat)
                RailRow(title: "Remote access", icon: "globe", page: "remote").badge(s["remote"]["pending"].arr.count).tag(Page.remote)
                RailRow(title: "Knowledge", icon: "books.vertical", page: "knowledge").tag(Page.knowledge)
                RailRow(title: "Usage", icon: "chart.bar", page: "usage").tag(Page.usage)
                RailRow(title: "Diagnostics", icon: "stethoscope", page: "diagnostics").badge(store.problems).tag(Page.diagnostics)
                RailRow(title: "Privacy & Security", icon: "lock.shield", page: "security").tag(Page.security)
                RailRow(title: "Guide", icon: "questionmark.circle", page: "guide").tag(Page.guide)
            }
            Section("Built from") {
                Label("Components", systemImage: "square.stack.3d.up").tag(Page.components)
                    .badge(Components.all.filter { $0.toggle != nil && !Components.isOn($0.id) }.count)
                OriginLegend()
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(s["running"].truthy ? Theme.good : Theme.muted).frame(width: 8, height: 8).padding(.top, 5)
                Text(s["status"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }
}

// MARK: - Pages

struct RestorePointsPage: View {
    @EnvironmentObject var store: Store
    @State private var points: [JSON] = []
    @State private var saving = false
    @State private var note = ""
    @State private var repo = ""
    @State private var pointToRestore: JSON?
    @State private var restoreData = false

    private var adoptedApps: [JSON] { store.state["apps"].arr.filter { $0["adopted"].truthy } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Restore points", component: "restore") {
                Text("Snapshots keep your app recoverable. Restoring saves the current state first, so it can be undone.")
                    .foregroundStyle(Theme.muted)
                HStack {
                    Button { prepareSave() } label: { Label("Save now", systemImage: "plus") }
                        .buttonStyle(Pill(primary: true)).disabled(adoptedApps.isEmpty)
                    if adoptedApps.isEmpty { Text("Adopt an app to save a restore point.").font(.caption).foregroundStyle(Theme.muted) }
                    Spacer()
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).help("Refresh restore points")
                }
            }
            if points.isEmpty {
                Card { Text("No restore points yet.").foregroundStyle(Theme.muted) }
            } else {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    RestorePointCard(point: point) { pointToRestore = point; restoreData = false }
                }
            }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $saving) { saveSheet }
        .sheet(isPresented: Binding(get: { pointToRestore != nil }, set: { if !$0 { pointToRestore = nil } })) { restoreSheet }
    }

    private func prepareSave() {
        repo = adoptedApps.first?["repo"].s ?? ""
        note = ""
        saving = true
    }

    private func load() {
        store.fetch({ J(Restore.list()) }) { points = $0.arr }
    }

    private var saveSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save restore point").font(.title2.weight(.semibold))
            Picker("App", selection: $repo) {
                ForEach(Array(adoptedApps.enumerated()), id: \.offset) { _, app in Text(app["name"].s).tag(app["repo"].s) }
            }
            TextField("Note", text: $note, prompt: Text("What are you saving?"))
            HStack { Spacer(); Button("Cancel") { saving = false }; Button("Save") {
                let selectedRepo = repo, selectedNote = note.trimmed
                saving = false
                store.act {
                    let point = try Restore.save(repo: selectedRepo, note: selectedNote)
                    return ["ok": true, "message": J("Restore point \(point["name"].s) saved.")]
                }
                load()
            }.buttonStyle(Pill(primary: true)).disabled(selectedRepoInvalid || note.trimmed.isEmpty) }
        }.padding(24).frame(width: 420)
    }

    private var selectedRepoInvalid: Bool { !adoptedApps.contains { $0["repo"].s == repo } }

    @ViewBuilder private var restoreSheet: some View {
        if let point = pointToRestore {
            let saved = point["saved"].strings
            VStack(alignment: .leading, spacing: 16) {
                Text("Restore \(point["name"].s)?").font(.title2.weight(.semibold))
                Text("The current state is saved first, so this can be undone.").foregroundStyle(Theme.muted)
                Text("This replaces: \(replacements(saved))").fixedSize(horizontal: false, vertical: true)
                Toggle("Also restore data", isOn: $restoreData)
                Text("Restoring data also restores config and requires restarting the app.").font(.caption).foregroundStyle(Theme.warn)
                HStack { Spacer(); Button("Cancel") { pointToRestore = nil }; Button("Restore") {
                    let name = point["name"].s, data = restoreData
                    pointToRestore = nil
                    store.act { let (_, lines) = try Restore.restore(name, data: data); return ["ok": true, "message": J(lines.joined(separator: "; "))] }
                    load()
                }.buttonStyle(Pill(primary: true)) }
            }.padding(24).frame(width: 460)
        }
    }

    private func replacements(_ saved: [String]) -> String {
        var items = saved.filter { ["code", "app"].contains($0) }
        if restoreData, saved.contains("data") { items += ["data", "config"] }
        return items.isEmpty ? "the saved state" : items.joined(separator: ", ")
    }
}

struct RestorePointCard: View {
    let point: JSON
    let restore: () -> Void
    private var date: String { fmtTime(point["at"].dbl, "MMM d, yyyy h:mm a") }
    var body: some View {
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack { Text(date).font(.headline); Chip(text: point["auto"].truthy ? "AUTO" : "MANUAL", color: point["auto"].truthy ? Theme.warn : Theme.accent) }
                    Text(point["note"].s.isEmpty ? "No note" : point["note"].s).foregroundStyle(Theme.text)
                    Text(point["repo"].s.components(separatedBy: "/").last ?? point["repo"].s).font(.caption).foregroundStyle(Theme.muted)
                    HStack { ForEach(point["saved"].strings, id: \.self) { Chip(text: $0.uppercased(), color: Theme.good) } }
                }
                Spacer()
                Button("Restore", action: restore).buttonStyle(Pill())
            }
        }
    }
}

struct DecisionsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let waits = store.state["waits"].arr
        if store.decisions.isEmpty && waits.isEmpty {
            Card { Label("Nothing needs you right now.", systemImage: "checkmark.circle").foregroundStyle(Theme.muted) }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(store.decisions.enumerated()), id: \.offset) { _, d in
                    Card {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
                            Text(d["text"].s).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            ForEach(Array(d["options"].strings.enumerated()), id: \.offset) { i, opt in
                                Button(opt) { store.act { try AppState.act(d["work"].int, opt) } }.buttonStyle(Pill(primary: i == 0))
                            }
                        }
                    }
                }
                ForEach(Array(waits.enumerated()), id: \.offset) { _, w in
                    Label(w.s, systemImage: "hourglass").font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct Pipeline: View {
    let stages: [JSON]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) {
            ForEach(Array(stages.enumerated()), id: \.offset) { _, s in
                let st = s["state"].s
                Chip(text: s["label"].s, color: Color.result(st), filled: st != "skip" && st != "todo")
            }
        } }
    }
}

/// Add an app by creating a scaffolded repo or safely adopting an existing Git checkout.
struct NewAppSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    var opened: (String) -> Void
    @State private var mode = "new"
    @State private var name = ""
    @State private var kind = "app"
    @State private var github = "private"
    @State private var busy = false
    @State private var error = ""
    @State private var plats: Set<String> = ["ios", "ipados"]
    @State private var repo = ""
    @State private var base = "HEAD"
    @State private var check: JSON = [:]
    @State private var checking = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add app").font(.title2.weight(.semibold))
            Picker("", selection: $mode) {
                Text("Create new").tag("new")
                Text("Use existing repo").tag("existing")
            }.pickerStyle(.segmented).labelsHidden()
            if mode == "existing" { existingFields } else { newFields }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if mode == "existing" { adoptButton } else { createButton }
            }
        }
        .padding(22).frame(width: 520)
        .onChange(of: name) { if mode == "existing" { runCheck() } }
        .onChange(of: base) { if mode == "existing" { runCheck() } }
    }

    private var platformFields: some View {
        HStack(spacing: 14) {
            Text("Build for").foregroundStyle(.secondary)
            ForEach([("iOS", "ios"), ("iPadOS", "ipados"), ("macOS", "macos")], id: \.1) { n, id in
                Toggle(n, isOn: Binding(get: { plats.contains(id) }, set: { if $0 { plats.insert(id) } else { plats.remove(id) } }))
            }
        }
    }

    private var newFields: some View {
        Group {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            Picker("Kind", selection: $kind) { ForEach(["app", "game", "tool"], id: \.self) { Text($0) } }.pickerStyle(.segmented)
            platformFields
            Picker("Repository", selection: $github) {
                Text("New private GitHub repo").tag("private"); Text("New public GitHub repo").tag("public"); Text("Local only").tag("none")
            }
            let slug = Projects.slugify(name)
            Text(slug.isEmpty ? " " : "Creates \(Files.join(Config.get("products_dir").s, slug))" + (github == "none" ? "" : " and github.com/<you>/\(slug) (via gh)"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private var existingFields: some View {
        Group {
            HStack {
                TextField("Repository folder", text: $repo).textFieldStyle(.roundedBorder).disabled(true)
                Button("Choose…") { chooseRepo() }.buttonStyle(Pill(primary: repo.isEmpty))
            }
            TextField("App name", text: $name).textFieldStyle(.roundedBorder)
            Picker("Kind", selection: $kind) { ForEach(["app", "game", "tool"], id: \.self) { Text($0) } }.pickerStyle(.segmented)
            platformFields
            if !check["branches"].arr.isEmpty {
                Picker("Base branch", selection: $base) {
                    Text("Current checkout").tag("HEAD")
                    ForEach(check["branches"].strings, id: \.self) { Text($0).tag($0) }
                }
                Text("Studio works in a separate `studio/\(Projects.slugify(name))` branch and worktree. Your checkout stays untouched.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if checking { HStack { ProgressView().controlSize(.small); Text("Checking repository…").foregroundStyle(.secondary) } }
            ForEach(Array(check["blockers"].strings.enumerated()), id: \.offset) { _, message in
                Label(message, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(check["notes"].strings.enumerated()), id: \.offset) { _, message in
                Label(message, systemImage: "info.circle.fill").font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var createButton: some View {
        Button(busy ? "Creating…" : "Create") {
            busy = true; error = ""
            let n = name, k = kind, pl = Projects.apple.filter { plats.contains($0) }, g = github == "none" ? nil : github
            let slug = Projects.slugify(n)
            store.fetch({ try Projects.new(n, kind: k, platforms: pl, github: g) }) { r in
                busy = false
                if let e = r["error"].str {
                    error = e
                    if (try? DB.project(slug)) != nil { store.message = e; store.refresh(); opened(slug); dismiss() }
                } else { store.message = "Created \(r["name"].s)"; store.refresh(); opened(r["slug"].s); dismiss() }
            }
        }
        .keyboardShortcut(.defaultAction).disabled(Projects.slugify(name).isEmpty || plats.isEmpty || busy)
    }

    private var adoptButton: some View {
        Button(busy ? "Adding…" : "Add to Studio") {
            busy = true; error = ""
            let r = repo, n = name, k = kind, pl = Projects.apple.filter { plats.contains($0) }, b = base
            store.fetch({ try Projects.adopt(r, n, kind: k, platforms: pl, base: b) }) { result in
                busy = false
                if let e = result["error"].str { error = e; runCheck() }
                else { store.message = "Added \(result["name"].s)"; store.refresh(); opened(result["slug"].s); dismiss() }
            }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(repo.isEmpty || Projects.slugify(name).isEmpty || plats.isEmpty || checking || busy || !check["blockers"].strings.isEmpty || check.isNull || check.obj.isEmpty)
    }

    private func chooseRepo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose repository"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        repo = url.path
        if name.trimmed.isEmpty { name = FileManager.default.displayName(atPath: url.path) }
        base = "HEAD"
        runCheck(selectSuggestedBase: true)
    }

    private func runCheck(selectSuggestedBase: Bool = false) {
        guard !repo.isEmpty else { check = [:]; return }
        let r = repo, n = name, b = base
        checking = true; error = ""
        store.fetch({ Projects.adoptCheck(r, n, base: b) }) { result in
            guard repo == r, name == n, base == b else { return }
            checking = false
            if let e = result["error"].str { error = e; check = [:]; return }
            check = result
            let suggested = result["suggested"].s
            if selectSuggestedBase, !suggested.isEmpty, suggested != base { base = suggested }
        }
    }
}

/// Empty next task in the workflow view: the app's lifecycle phase and suggestion chips (from AppState.suggestions: failing checks,
/// unresolved failures, missing QA/release, deferred plan features, open GitHub issues via the GitHub MCP bridge) fill an editable draft; Queue adds it like the queue_work MCP tool.
struct NextTaskCard: View {
    @EnvironmentObject var store: Store
    let slug: String, family: String
    @State private var options: [JSON] = []
    @State private var kind = "feature"
    @State private var title = ""
    @State private var details = ""
    @State private var picked = -1
    @State private var life: JSON = [:]
    @State private var loaded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.dashed").foregroundStyle(Theme.accent)
                Text("Next task").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Picker("", selection: $kind) { ForEach(["product", "feature", "fix", "qa", "release"], id: \.self) { Text($0) } }
                    .labelsHidden().frame(width: 110)
            }
            if !loaded { ProgressView().controlSize(.small) }
            if !life["summary"].s.isEmpty {
                Text(life["summary"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(life["attention"].strings, id: \.self) { Text("Needs you: \($0)").font(.caption).foregroundStyle(Theme.muted).lineLimit(2) }
            }
            FlowChips(options: options, picked: picked) { i in
                let o = options[i]
                picked = i; kind = o["kind"].s; title = o["title"].s; details = o["details"].s
            }
            TextField("What should the studio do next?", text: $title).textFieldStyle(.roundedBorder)
            TextField("Details for the agents (optional)", text: $details, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
            HStack {
                if picked >= 0, picked < options.count { Text(options[picked]["why"].s).font(.caption).foregroundStyle(Theme.muted) }
                Spacer()
                Button("Queue") {
                    let (k, t, d) = (kind, title, details)
                    // A suggestion's start step applies only while its title is unchanged (an edited draft is the owner's own task).
                    let st = picked >= 0 && picked < options.count && options[picked]["title"].s == t && options[picked]["kind"].s == k ? options[picked]["start"].s : ""
                    store.act { AppState.enqueue(slug, k, t, os: family, details: d, start: st) }
                    title = ""; details = ""; picked = -1
                }
                .buttonStyle(Pill(primary: true)).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14).frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .onAppear {
            store.fetch({ ["life": try AppState.lifecycle(slug, family), "options": .array(try AppState.suggestions(slug, family))] }) { res in
                let r = res["options"]
                options = r.arr; life = res["life"]; loaded = true
                if let first = r.arr.first, !first["title"].s.isEmpty { picked = 0; kind = first["kind"].s; title = first["title"].s; details = first["details"].s }
            }
        }
    }
}

/// Suggestion chips, wrapped onto rows.
struct FlowChips: View {
    let options: [JSON], picked: Int
    let pick: (Int) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stride(from: 0, to: options.count, by: 2)), id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row..<min(row + 2, options.count), id: \.self) { i in
                        let o = options[i]
                        Button { pick(i) } label: {
                            Text(o["title"].s.isEmpty ? "+ Something else" : "\(o["kind"].s): \(o["title"].s)").font(.caption).lineLimit(1)
                        }
                        .buttonStyle(Pill(primary: i == picked))
                    }
                }
            }
        }
    }
}

struct HomePage: View {
    @EnvironmentObject var store: Store
    @Binding var page: Page
    @State private var addConnection = false
    @State private var setupSheet = false
    @State private var setupOffered = false
    @AppStorage("connView") private var connView = "overview"
    var body: some View {
        let apps = store.state["apps"].arr, setup = store.state["setup"]
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome to Game Studio").font(.system(size: 30, weight: .medium))
                        .foregroundStyle(LinearGradient(colors: [Theme.accent, Theme.rgb(0xC58AF9)], startPoint: .leading, endPoint: .trailing))
                    Text(store.state["status"].s).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { setupSheet = true } label: {
                    Label(setup["missing"].int == 0 ? "Setup: all installed" : "Setup checklist", systemImage: setup["missing"].int == 0 ? "checkmark.circle" : "checklist")
                }.buttonStyle(Pill()).help("What this Mac needs for the studio to work, and how to install it")
            }
            if setup["required_missing"].int + setup["recommended_missing"].int > 0 { SetupBanner(setup: setup) { setupSheet = true } }
            section("Connections") {
                let links = store.state["links"].arr, running = store.state["running"].truthy
                let apps = links.filter { !MCPHub.isServer($0) }, servers = links.filter(MCPHub.isServer)
                HStack(spacing: 12) {
                    Text("\(apps.filter { $0["active"].truthy }.count) of \(apps.count) apps connected · \(apps.filter { $0["state"].s == "on" }.count) live now · \(servers.filter { $0["active"].truthy }.count) servers in use")
                        .font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    Spacer()
                    Picker("", selection: $connView) { Text("Overview").tag("overview"); Text("Flow").tag("flow") }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                    Button { store.vscodeSheet = true } label: { Label("VS Code extension", systemImage: "chevron.left.forwardslash.chevron.right") }.buttonStyle(Pill())
                        .help("Install, update, remove or reload the studio's VS Code extension")
                    Button { addConnection = true } label: { Label("Manage connections", systemImage: "slider.horizontal.3") }.buttonStyle(Pill())
                }
                if connView == "flow" { MCPHub(links: links, running: running) } else { ConnectionOverview(links: links, running: running) }
            }
            .sheet(isPresented: $addConnection) { ManageConnections() }
            .sheet(isPresented: $setupSheet) { SetupSheet().environmentObject(store) }
            .onReceive(store.$state) { s in         // a new Mac: open the checklist once per launch while something required is missing
                guard !setupOffered, !s["setup"].isNull else { return }
                setupOffered = true
                if s["setup"]["required_missing"].int > 0 { setupSheet = true }
            }
            .sheet(isPresented: $store.vscodeSheet) { VSCodeExtensionSheet() }
            section(store.decisions.isEmpty ? "Decisions" : "Needs your decision (\(store.decisions.count))") { DecisionsView() }
            section("Apps") {
                HStack {
                    if apps.isEmpty { Text("No apps yet. Create one or add an existing repository.").foregroundStyle(Theme.muted) }
                    Spacer()
                    Button { store.newApp = true } label: { Label("Add app", systemImage: "plus") }.buttonStyle(Pill(primary: true))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                    ForEach(Array(apps.enumerated()), id: \.offset) { _, a in
                        Button { page = .app(a["slug"].s) } label: {
                            Card(title: a["name"].s) {
                                HStack { Chip(text: a["kind"].s); if a["state"].s != "active" { Chip(text: a["state"].s, color: Theme.warn) } }
                                Text(a["now"].s).font(.callout).foregroundStyle(Theme.muted).lineLimit(3).multilineTextAlignment(.leading)
                                Pipeline(stages: a["pipeline"].arr)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
            c()
        }
    }
}

/// How the studio is wired, read left to right like a workflow:
/// ① apps you chat in (their own AI) start the studio's owner MCP server → ② the studio queues work and its scheduler
/// → ③ runs Claude / Codex CLIs per work step (models by tier) → ④ the MCP tools those agents (and the studio) use.
/// Card colour = state (green live, amber configured/ready, grey off). ⇄ marks one product on both ends (e.g. Xcode).
struct MCPHub: View {
    @EnvironmentObject var store: Store
    let links: [JSON], running: Bool
    @State private var editing: JSON?
    static func color(_ s: String) -> Color { s == "on" ? Theme.good : s == "off" ? Theme.warn : s == "info" ? Theme.accent : Theme.muted }
    static func isServer(_ l: JSON) -> Bool { l["kind"].s == "server" }

    var body: some View {
        let apps = links.filter { !Self.isServer($0) }, servers = links.filter(Self.isServer)
        let providers = store.state["models"]["providers"].arr
        VStack(alignment: .leading, spacing: 6) {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 0) {
                column("① You chat in", "Each app runs its own AI and starts the studio's server when it needs it.") {
                    ForEach(apps, id: \.["id"].s) { l in card(l, ai: l["ai"].s, how: l["how"].s) }
                }
                step("starts `studio mcp`\n(owner tools)")
                column("② Studio", "Your queue, decisions and settings. No AI of its own.") {
                    FlowCard(icon: "gamecontroller.fill", title: "Studio", state: running ? "on" : "off",
                             lines: [running ? "scheduler running" : "scheduler stopped", "\(store.state["queued"].int) item(s) queued",
                                     "owner MCP server: queue work, status, models"])
                }
                step("runs one agent CLI\nper work step")
                column("③ Studio agents", "Headless CLIs on your subscriptions; tier → model is set in Models.") {
                    ForEach(providers, id: \.["name"].s) { p in
                        let t = p["tiers"]
                        FlowCard(icon: "cpu", title: p["name"].s == "claude" ? "Claude Code CLI" : p["name"].s == "codex" ? "Codex CLI" : p["name"].s,
                                 state: "info",
                                 lines: ["cheap · \(t["cheap"].s)", "standard · \(t["standard"].s)", "deep · \(t["deep"].s)"].filter { !$0.hasSuffix("· ") })
                    }
                }
                step("each run starts its\nstudio role server\n+ tools below")
                column("④ Tools agents use", "MCP servers the studio or its agents start; you add more in Manage.") {
                    FlowCard(icon: "wrench.and.screwdriver", title: "Studio role server", state: "on",
                             lines: ["agent CLI starts `studio mcp --role <specialist>`", "only that specialist's tools"])
                    ForEach(servers, id: \.["id"].s) { l in card(l, ai: "used by \(l["users"].s)", how: l["how"].s) }
                }
            }
            .padding(.vertical, 4)
        }
        Text("Border: green = live now · amber = set up, not running · grey = off · dotted ⇄ = same product on both ends. Right-click a connection to manage it.")
            .font(.caption2).foregroundStyle(Theme.muted)
        }
        .sheet(item: Binding(get: { editing.map { IdJSON(j: $0) } }, set: { editing = $0?.j })) { ConnectionForm(existing: $0.j) }
    }

    func card(_ l: JSON, ai: String, how: String) -> some View {
        let both = !l["pair"].s.isEmpty && links.contains { $0["id"].s == l["pair"].s }
        return FlowCard(icon: Self.isServer(l) ? "server.rack" : l["kind"].s == "remote" ? "globe" : "macwindow", title: l["name"].s, state: l["state"].s,
                        lines: [ai, how, l["detail"].s].filter { !$0.isEmpty }, badge: both ? "⇄ both ways" : "", dim: !(l["active"].truthy || l["kind"].s == "remote"))
            .contextMenu { ConnectionMenu(l: l, edit: { editing = l }) }
    }

    func column<C: View>(_ title: String, _ sub: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).kerning(0.6).foregroundStyle(Theme.text)
            Text(sub).font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            content()
        }
        .frame(width: 230, alignment: .topLeading)
    }

    func step(_ label: String) -> some View {
        VStack(spacing: 4) {
            Spacer().frame(height: 60)
            Image(systemName: "arrow.right").font(.title3.weight(.semibold)).foregroundStyle(Theme.accent)
            Text(label).font(.caption2).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(width: 110)
    }
}

/// The high-level picture: Studio in the centre, every connection around it (apps on the left half, servers on the right),
/// line colour = state, solid = live. Use it to see how many apps are connected at a glance.
struct ConnectionOverview: View {
    let links: [JSON], running: Bool
    var body: some View {
        let ordered = links.filter { !MCPHub.isServer($0) } + links.filter(MCPHub.isServer)
        let n = max(ordered.count, 1), height = CGFloat(n > 8 ? 300 + (n - 8) * 24 : 300)
        GeometryReader { g in
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let rx = g.size.width / 2 - min(95, g.size.width * 0.14), ry = g.size.height / 2 - 30
            let spots = (0..<n).map { i -> CGPoint in                      // apps fill the left half top→bottom, servers the right
                let a = Double.pi * 0.5 + Double(i) * 2 * .pi / Double(n) + .pi / Double(n)
                return CGPoint(x: c.x + rx * cos(a), y: c.y - ry * sin(a))
            }
            ZStack {
                ForEach(Array(ordered.enumerated()), id: \.offset) { i, l in
                    Path { p in p.move(to: c); p.addLine(to: spots[i]) }
                        .stroke(MCPHub.color(l["state"].s), style: StrokeStyle(lineWidth: 2, dash: l["state"].s == "on" ? [] : [6, 5]))
                }
                VStack(spacing: 2) {
                    Image(systemName: "gamecontroller.fill").font(.title3)
                    Text("Studio").font(.headline)
                    Text(running ? "running" : "stopped").font(.caption2).foregroundStyle(running ? Theme.good : Theme.muted)
                }
                .foregroundStyle(Theme.text).frame(width: 110, height: 76)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.accent, lineWidth: 2))
                .position(c)
                ForEach(Array(ordered.enumerated()), id: \.offset) { i, l in
                    HStack(spacing: 5) {
                        Image(systemName: MCPHub.isServer(l) ? "server.rack" : l["kind"].s == "remote" ? "globe" : "macwindow")
                            .font(.caption2).foregroundStyle(MCPHub.color(l["state"].s))
                        Text(l["name"].s).font(.caption.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(MCPHub.color(l["state"].s).opacity(0.7)))
                    .opacity(l["active"].truthy || l["kind"].s == "remote" ? 1 : 0.55)
                    .help("\(MCPHub.isServer(l) ? "Server the studio uses" : "App that uses the studio") · \(l["detail"].s)")
                    .position(spots[i])
                }
                Text("APPS").font(.caption2.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted).position(x: 24, y: 10)
                Text("SERVERS").font(.caption2.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted).position(x: g.size.width - 34, y: 10)
            }
        }
        .frame(height: height)
    }
}

/// One box in the connection flow.
struct FlowCard: View {
    let icon: String, title: String, state: String, lines: [String]
    var badge = "", dim = false
    var body: some View {
        let c = MCPHub.color(state)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.caption).foregroundStyle(c)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 0)
                if !badge.isEmpty { Text(badge).font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent) }
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { i, t in
                Text(t).font(.caption2).foregroundStyle(i == 0 ? Theme.text.opacity(0.85) : Theme.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(badge.isEmpty ? c.opacity(0.6) : Theme.accent,
                                                           style: StrokeStyle(lineWidth: badge.isEmpty ? 1 : 1.4, dash: badge.isEmpty ? [] : [3, 4])))
        .opacity(dim ? 0.6 : 1)
    }
}

struct IdJSON: Identifiable { let j: JSON; var id: String { j["id"].s } }

/// Run one connection action and refresh; the result goes to the status bar.
@MainActor func connectionAction(_ store: Store, _ f: @escaping () -> String) {
    let r = f()
    store.message = r.hasPrefix("OK ") ? String(r.dropFirst(3)) : r
    store.refresh()
}

/// Shared actions for a connection row or card.
struct ConnectionMenu: View {
    @EnvironmentObject var store: Store
    let l: JSON, edit: () -> Void
    /// Install/update, remove or reload the studio's VS Code extension off the main thread.
    func ext(_ action: String) {
        store.act { let (head, _) = try VSCodeBridge.manage(action); return ["ok": true, "message": J("VS Code: " + head)] }
    }
    var body: some View {
        if l["kind"].s == "remote" {
            Text("Start or stop under Remote access")
        } else {
            if !(l["kind"].s == "server" && l["builtin"].truthy) { Button("Configure…", action: edit) }
            let id = l["id"].s, on = l["active"].truthy
            Button(on ? "Deactivate" : "Activate") { connectionAction(store) { Connections.setActive(id, !on) } }
            Button("Delete", role: .destructive) { connectionAction(store) { Connections.delete(id) } }
            if id == "vscode-tools" {
                Divider()
                Button("Manage VS Code extension…") { store.vscodeSheet = true }
                let info = l["extension"]
                Button(info["installed"].s.isEmpty ? "Install extension" : info["state"].s == "outdated" ? "Update extension to \(info["bundled"].s)" : "Reinstall extension") { ext("install") }
                if info["windows"].arr.contains(where: { $0["reload"].truthy }) { Button("Reload outdated VS Code windows") { ext("reload") } }
                if !info["installed"].s.isEmpty { Button("Remove extension") { ext("remove") } }
            }
        }
    }
}

/// The studio's VS Code extension in one place: versions, install/update/remove, automatic updates, and each VS Code window
/// serving it (version, answering or not, reload). Everything goes through VSCodeBridge, the same code as `studio vscode-ext`.
struct VSCodeExtensionSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var r: JSON = [:]
    @State private var busy = "Checking…"
    @State private var note = ""
    @State private var failed = false
    @State private var autoUpdate = true
    @State private var confirmRemove = false
    @State private var reloadAsk: Int?          // a window's pid, or 0 for every outdated window

    var body: some View {
        let inst = r["installed"].s, bundled = r["bundled"].s, state = r["state"].s, wins = r["windows"].arr
        let stale = wins.filter { $0["reload"].truthy }.count
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("VS Code extension").font(.title2.weight(.semibold))
                Spacer()
                if !busy.isEmpty { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(Theme.muted) }
            }
            Text("Game Studio MCP gives the studio and its agents VS Code's language tools (errors, symbols, definitions, references) from every open window.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Card {
                HStack(spacing: 8) {
                    Circle().fill(state == "ok" ? (wins.isEmpty ? Theme.warn : Theme.good) : state == "outdated" ? Theme.warn : Theme.muted).frame(width: 9, height: 9)
                    Text(r["head"].s.isEmpty ? "Checking…" : r["head"].s).font(.callout.weight(.medium)).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Chip(text: inst.isEmpty ? "not installed" : "installed \(inst)", color: inst.isEmpty ? Theme.muted : Theme.good)
                    if !bundled.isEmpty { Chip(text: "this Studio ships \(bundled)", color: state == "outdated" ? Theme.warn : Theme.muted) }
                    if !r.obj.isEmpty && !r["vscode"].truthy { Chip(text: "VS Code not found", color: Theme.bad) }
                }
                HStack(spacing: 8) {
                    Button(inst.isEmpty ? "Install" : state == "outdated" ? "Update to \(bundled)" : "Reinstall") { run(inst.isEmpty ? "Installing…" : "Updating…", "install") }
                        .buttonStyle(Pill(primary: inst.isEmpty || state == "outdated")).disabled(!r["vscode"].truthy)
                    if stale > 0 { Button("Reload \(stale) outdated window\(stale == 1 ? "" : "s")") { reloadAsk = 0 }.buttonStyle(Pill()) }
                    Button("Check now") { check() }.buttonStyle(Pill())
                    Spacer()
                    if !inst.isEmpty { Button("Remove", role: .destructive) { confirmRemove = true }.buttonStyle(Pill()) }
                }.disabled(!busy.isEmpty)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(failed ? Theme.bad : Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
            Card(title: "Settings") {
                Toggle("Let the studio and its agents use VS Code tools", isOn: Binding(get: { r["active"].truthy }, set: { on in
                    r["active"] = .bool(on)
                    connectionAction(store) { Connections.setActive("vscode-tools", on) }
                    check()
                }))
                Toggle("Update the extension automatically when Studio ships a newer one", isOn: Binding(get: { autoUpdate }, set: { on in
                    autoUpdate = on
                    Config.set("vscode.auto_update", .bool(on))
                }))
                Text("The studio checks the extension every few minutes while it runs and tells you when a window needs a reload.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }.toggleStyle(.switch).controlSize(.small)
            Card(title: wins.isEmpty ? "VS Code windows" : "VS Code windows (\(wins.count))") {
                if wins.isEmpty {
                    Text(inst.isEmpty ? "Install the extension, then open or reload a VS Code window." : "No window is serving the extension. Open VS Code, or reload its windows (Developer: Reload Window).")
                        .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(wins, id: \.["pid"].int) { w in windowRow(w) }
                    }
                }.frame(maxHeight: 170)
            }
            if !r["issues"].strings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(r["issues"].strings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn) }
                }.textSelection(.enabled)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 600)
        .onAppear { let saved = Config.get("vscode.auto_update"); autoUpdate = saved.isNull || saved.truthy; check() }
        .confirmationDialog("Remove the VS Code extension?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { run("Removing…", "remove") }
        } message: { Text("Agents lose VS Code's language tools until you install it again.") }
        .confirmationDialog(reloadAsk == 0 ? "Reload every outdated VS Code window?" : "Reload this VS Code window?",
                            isPresented: Binding(get: { reloadAsk != nil }, set: { if !$0 { reloadAsk = nil } }), titleVisibility: .visible) {
            Button("Reload") { let pid = reloadAsk ?? 0; run("Reloading…", "reload", window: pid == 0 ? nil : pid) }
        } message: { Text("Terminals and chats running in the window restart, including any agent session in it.") }
    }

    func windowRow(_ w: JSON) -> some View {
        let names = w["folders"].strings.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        let answers = w["responding"].truthy, old = w["reload"].truthy
        let detail = "extension \(w["version"].s) · process \(w["pid"].int)" + (answers ? "" : " · not answering") + (old ? " · needs a reload" : "")
        return HStack(spacing: 8) {
            Circle().fill(!answers ? Theme.bad : old ? Theme.warn : Theme.good).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(names.isEmpty ? "No folder open" : names).font(.callout.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(Theme.muted)
            }.help(w["folders"].strings.joined(separator: "\n"))
            Spacer()
            Button("Reload") { reloadAsk = w["pid"].int }.buttonStyle(Pill()).disabled(!busy.isEmpty)
                .help("Reload this VS Code window. Its terminals and chats restart.")
        }
    }

    /// Fresh report with one ping per window.
    func check() {
        busy = "Checking…"
        store.fetch({ VSCodeBridge.report(ping: true) }) { r = $0; busy = "" }
    }

    func run(_ label: String, _ action: String, window: Int? = nil) {
        busy = label; note = ""
        store.fetch({
            let (head, lines) = try VSCodeBridge.manage(action, window: window)
            return ["note": J(([head] + lines).joined(separator: "\n"))]
        }) { result in
            failed = !result["error"].s.isEmpty
            note = failed ? result["error"].s : result["note"].s
            store.refresh()
            // A reloaded window needs a moment to come back on a new socket.
            DispatchQueue.main.asyncAfter(deadline: .now() + (action == "reload" ? 5 : 0)) { check() }
        }
    }
}

/// Every connection in one list: active switch, configure, delete; Add below. Deleted built-ins return through Add.
struct ManageConnections: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: JSON?
    @State private var adding = false
    @State private var confirmDelete: JSON?
    @AppStorage("connHelp") private var showHelp = true
    var body: some View {
        let rows = store.state["links"].arr
        VStack(alignment: .leading, spacing: 12) {
            Text("Connections").font(.title2.weight(.semibold))
            Text("Deactivate keeps a connection here to switch back on later; Delete removes it (built-ins can be added back).")
                .font(.caption).foregroundStyle(Theme.muted)
            let unknown = store.state["unknown_clients"].strings
            if !unknown.isEmpty {
                Label("Connected right now under a client name no connection expects: \(unknown.map { "“\($0)”" }.joined(separator: ", ")). If one of your apps was updated and now reports a new name, press ⚙ on it and add that name to “Client name it reports”.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(ConnectionHelp.groups, id: \.title) { g in
                        let members = rows.filter { g.kinds.contains($0["kind"].s == "remote" ? "remote" : $0["kind"].s) }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(g.title, systemImage: g.icon).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                                Spacer()
                                if g.kinds.contains("client") || g.kinds.contains("server") {
                                    Button { adding = true } label: { Label("Add", systemImage: "plus") }.buttonStyle(.borderless)
                                }
                            }
                            if showHelp {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(g.steps, id: \.self) { Text(.init($0)).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                                }.textSelection(.enabled)
                            }
                            ForEach(members, id: \.["id"].s) { row($0) }
                            if members.isEmpty && !g.kinds.isEmpty { Text("None yet.").font(.caption).foregroundStyle(Theme.muted) }
                        }
                    }
                }
            }
            .frame(minHeight: 280)
            HStack {
                Button { adding = true } label: { Label("Add connection", systemImage: "plus") }.buttonStyle(Pill(primary: true))
                Toggle("Show setup steps", isOn: $showHelp).toggleStyle(.checkbox)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 680, height: 640)
        .sheet(isPresented: $adding) { ConnectionForm(existing: nil) }
        .sheet(item: Binding(get: { editing.map { IdJSON(j: $0) } }, set: { editing = $0?.j })) { ConnectionForm(existing: $0.j) }
        .confirmationDialog("Delete \(confirmDelete?["name"].s ?? "")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let c = confirmDelete { connectionAction(store) { Connections.delete(c["id"].s) } }; confirmDelete = nil }
        } message: { Text(confirmDelete?["kind"].s == "client" ? "Its game-studio entry is removed from the app's MCP config." : "Agents stop using it.") }
    }

    func row(_ l: JSON) -> some View {
        let remote = l["kind"].s == "remote", fixed = l["kind"].s == "server" && l["builtin"].truthy, id = l["id"].s
        return HStack(spacing: 10) {
            Circle().fill(MCPHub.color(l["state"].s)).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(l["name"].s).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                    Chip(text: remote ? "remote" : l["kind"].s == "client" ? "uses studio" : "studio uses")
                }
                Text(l["detail"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).textSelection(.enabled)
                if l["kind"].s == "client" {
                    HStack(spacing: 6) {
                        Text("Assumes").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                        if !l["defaults"].isNull { Chip(text: l["edited"].truthy ? "edited by you" : "studio default", color: l["edited"].truthy ? Theme.accent : Theme.muted) }
                    }
                    Text(verbatim: "config file \(l["path"].s)\nservers key \(l["key"].s) · client name it reports \(l["match"].s)")
                        .font(.caption2.monospaced()).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else if !l["assumes"].s.isEmpty {
                    Text("Assumes (fixed in this studio version)").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                    Text(.init(l["assumes"].s)).font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !l["hint"].s.isEmpty {
                    Text(.init(l["hint"].s)).font(.caption2).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if remote { Text("Remote access panel").font(.caption).foregroundStyle(Theme.muted) }
            else {
                Toggle("", isOn: Binding(get: { l["active"].truthy }, set: { v in connectionAction(store) { Connections.setActive(id, v) } }))
                    .toggleStyle(.switch).labelsHidden().help(l["active"].truthy ? "Deactivate" : "Activate")
                Button { editing = l } label: { Image(systemName: "gearshape") }.buttonStyle(.borderless).disabled(fixed)
                    .help(fixed ? "Built in: nothing to configure" : "Configure")
                Button { confirmDelete = l } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
    }
}

/// Connection groups for Manage connections: which kinds each holds and how they come to exist. Plain facts, no AI involved in setup.
enum ConnectionHelp {
    struct Group { let icon: String, title: String, kinds: Set<String>, steps: [String] }
    static let groups: [Group] = [
        Group(icon: "macwindow", title: "Apps that use the studio", kinds: ["client"], steps: [
            "Switch one on (or `studio connect <app>`): the studio writes a `game-studio` entry into the app's MCP config (a .bak-studio backup is kept).",
            "Restart or reload the app; its AI then starts `studio mcp --role owner` (stdio) on demand, and the dot turns green while it runs.",
            "Switching off removes the entry; ⚙ edits the config path, key and client name.",
            "**Assumes** on each row is what this studio version expects of that app: where its MCP config file is, the key it lists servers under, and the name it reports when it connects. If an app update changes one, the row stays grey after you switch it on, or never turns green while the app is running: press ⚙ and correct the value (⚙ can also put the default back).",
        ]),
        Group(icon: "globe", title: "Remote (ChatGPT)", kinds: ["remote"], steps: [
            "Start Remote access on Home; it opens a Cloudflare tunnel and shows a connector URL.",
            "In ChatGPT (browser) › Plugins › + › Add custom MCP server, paste the URL and sign in with the code this Mac shows. Release approvals stay in this app.",
        ]),
        Group(icon: "server.rack", title: "Servers the studio uses", kinds: ["server"], steps: [
            "GitHub: `brew install github-mcp-server` and `gh auth login`. Xcode tools: built into recent Xcode (`xcrun mcpbridge`). Both start on first use. Missing tools and their install commands are on Home › Setup checklist.",
            "Built-in servers show the command and token source the studio assumes. Those are fixed: if the tool changes them, update Game Studio.",
            "Your own: Add › Custom MCP server › a command (`npx -y …`) or an https URL. Every agent run gets its tools, auto-approved, so add only servers you trust.",
        ]),
        Group(icon: "cpu", title: "Studio agents (Claude Code CLI, Codex CLI)", kinds: [], steps: [
            "Nothing to connect: the scheduler runs them per work step on your subscriptions, each with only its specialist's studio tools plus the servers above.",
        ]),
    ]
}

/// Add or configure a connection: an app that uses the studio (preset or any app by its MCP config file), or a server the agents use.
struct ConnectionForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let existing: JSON?
    @State private var kind = "client"
    @State private var preset = ""
    @State private var name = ""
    @State private var path = ""
    @State private var key = "mcpServers"
    @State private var match = ""
    @State private var target = ""
    @State private var result = ""
    var body: some View {
        let editing = existing != nil, choices = Connections.addable()
        VStack(alignment: .leading, spacing: 12) {
            Text(editing ? "Configure \(existing!["name"].s)" : "Add connection").font(.title2.weight(.semibold))
            if !editing {
                HStack(alignment: .top, spacing: 12) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            group("Apps that use the studio", "The app starts the studio's MCP server and calls its owner tools.")
                            ForEach(choices, id: \.id) { c in option("client", c.id, c.name, "app.connected.to.app.below.fill") }
                            option("client", "", "Other app…", "plus.app")
                            group("Servers the studio uses", "Agents get this server's tools on every run.").padding(.top, 8)
                            option("server", "", "Custom MCP server…", "server.rack")
                        }
                    }.frame(width: 200, height: 300)
                    Divider()
                    details.frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else { details }
            if !result.isEmpty { Text(result).font(.caption).foregroundStyle(result.hasPrefix("OK") ? Theme.good : Theme.bad).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing ? "Save" : "Add") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: editing ? 500 : 640)
        .onAppear {
            if let e = existing {
                kind = e["kind"].s; name = e["name"].s; path = e["path"].s; key = e["key"].s; match = e["match"].s; target = e["target"].s
            } else { pick("client", choices.first?.id ?? "") }
        }
    }

    @ViewBuilder var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if kind == "client" {
                Text("How it's set up").font(.caption.weight(.semibold))
                Text("The studio adds a game-studio entry to the app's MCP config file below (a backup is kept). The app starts `studio mcp --role owner` over stdio, and its card turns green while it has a live session. Edit any field to match your install.")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                field("Name", "e.g. Cursor", $name)
                field("MCP config file", "e.g. ~/.myapp/mcp.json", $path)
                field("Servers key", "mcpServers, servers, or toml for Codex-style TOML", $key)
                field("Client name it reports", "e.g. cursor (| separates several)", $match)
                if let t = Connections.template(existing?["id"].s ?? preset) {
                    let same = (t.path, t.key, t.match) == (path, key, match)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("What the studio assumes about \(t.name)").font(.caption.weight(.semibold))
                            Chip(text: same ? "studio default" : "edited", color: same ? Theme.muted : Theme.accent)
                            Spacer()
                            if !same { Button("Restore defaults") { path = t.path; key = t.key; match = t.match }.buttonStyle(.borderless).font(.caption) }
                        }
                        Text(verbatim: "config file  \(t.path)\nservers key  \(t.key)\nclient name  \(t.match)")
                            .font(.caption2.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                        Text("These were correct when this studio version was built. \(t.name) decides them, so an update of it can change them: if it stops connecting, check its MCP documentation and correct the fields above. The client name is matched against what the app reports when it connects, ignoring case; an unexpected name is shown at the top of Manage connections.")
                            .font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                }
            } else {
                Text("How it's set up").font(.caption.weight(.semibold))
                Text("The studio passes this server to every agent run, on Claude and Codex: a command is started over stdio, a URL is reached over HTTP. Tool calls are approved automatically, so add only servers you trust.")
                    .font(.caption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                field("Name", "e.g. Sentry", $name)
                field("Command or URL", "npx -y @scope/server  or  https://…/mcp", $target)
            }
        }
    }

    func field(_ label: String, _ hint: String, _ v: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(Theme.muted)
            TextField(hint, text: v).textFieldStyle(.roundedBorder)
        }
    }

    func group(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
            Text(note).font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    func option(_ k: String, _ id: String, _ label: String, _ icon: String) -> some View {
        let on = kind == k && preset == id
        return Button { pick(k, id) } label: {
            Label(label, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).padding(.horizontal, 6)
                .background(on ? Theme.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    func pick(_ k: String, _ id: String) {
        kind = k; preset = id; result = ""
        if let t = Connections.template(id) { name = t.name; path = t.path; key = t.key; match = t.match }
        else { name = ""; path = ""; key = "mcpServers"; match = ""; target = "" }
    }

    func save() {
        if existing == nil, kind == "client", let t = Connections.template(preset), (t.name, t.path, t.key, t.match) != (name, path, key, match) { preset = "" }
        if let e = existing {
            result = Connections.update(e["id"].s, kind == "client" ? ["name": name, "path": path, "key": key, "match": match] : ["name": name, "target": target])
        } else {
            result = kind == "client" ? Connections.addClient(preset: preset, name: name, path: path, key: key, match: match)
                                      : Connections.addServer(name: name, target: target)
        }
        if result.hasPrefix("OK") || result.hasPrefix("skip") { connectionAction(store) { result }; dismiss() }
    }
}

/// Switch an app between the shared folder (studio works in the owner's checkout) and a separate studio copy (worktree + branch).
struct FolderModeCard: View {
    let slug: String, separate: Bool, s: JSON
    @EnvironmentObject var store: Store
    @State private var confirm = false
    @State private var guide = false
    var body: some View {
        let ahead = s["ahead"].int, mine = s["mine"].int, base = s["base"].s.isEmpty ? "your base branch" : s["base"].s
        let blocked = separate && (s["busy"].truthy || s["dirty"].truthy || ahead > 0)
        Card(title: "Where the studio works") {
            Label(separate ? "Now: separate copy. The studio commits on \(s["branch"].s) in its own folder; you combine the two branches."
                           : "Now: shared folder. The studio commits straight onto the branch checked out in your folder. Nothing to combine.",
                  systemImage: separate ? "square.on.square" : "folder").font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { confirm = true } label: { Label(separate ? "Switch to shared folder…" : "Switch to separate copy…", systemImage: "arrow.left.arrow.right") }
                    .buttonStyle(Pill()).disabled(blocked)
                if blocked { Text(ahead > 0 ? "First add the studio's \(ahead) commits to \(base) (or throw them away)." : "Available when no work is running and the studio's copy is clean.")
                    .font(.caption).foregroundStyle(Theme.warn) }
                Spacer()
            }
            DisclosureGroup("Which one should I use, and is switching safe?", isExpanded: $guide) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• Separate copy (safer): the studio never touches your folder. Pick it if you also edit this code yourself. After work finishes, press Combine to bring it into \(base).")
                    Text("• Shared folder (simpler): the studio edits and commits in your folder. Pick it if only the studio changes this code. Commit your own edits before work runs.")
                    Text("• Switching never deletes commits or your uncommitted files. It is refused while work is unfinished or the studio has commits you have not combined, and the old studio tip is kept as a backup.")
                    Text("• Switched by mistake? Press the button above again to switch back; you end up where you started.")
                    Text(separate ? "• Next: queue work as usual, then use Combine in the card below."
                                  : (mine > 0 ? "• Next: you have \(mine) uncommitted files here. Commit them before the studio runs work, or switch to a separate copy."
                                              : "• Next: nothing to do. The studio's commits appear directly in your folder."))
                        .foregroundStyle(!separate && mine > 0 ? Theme.warn : Theme.muted)
                }.font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }.font(.caption)
        }
        .confirmationDialog(separate ? "Let the studio work in your own folder?" : "Give the studio its own copy?", isPresented: $confirm) {
            Button("Switch") { store.act { AppState.setShared(slug, separate) } }
        } message: {
            Text(separate ? "The studio's worktree and \(s["branch"].s) are removed (a backup ref is kept; nothing of yours changes). From then on its agents edit and commit in your folder, so commit your own edits before work runs. You can switch back any time."
                          : "A worktree on studio/\(slug) is created from the last commit on \(base). Your folder is no longer touched by the studio; you bring its work in with Combine."
                            + (mine > 0 ? " Your \(mine) uncommitted files stay in your folder, but the studio will not see them until you commit them." : "") + " You can switch back any time.")
        }
    }
}

/// One local checkout: path, branch, last commit, uncommitted changes, upstream, and its remotes (GitHub links open in the browser).
/// The studio's branch vs the owner's base branch: update (fast-forward or merge), reset with a list of what is dropped, undo.
/// Every action is refused by the engine while work runs or the worktree has changes, and keeps a backup first.
struct SyncCard: View {
    let slug: String, s: JSON
    @EnvironmentObject var store: Store
    @State private var confirm: Sync.Mode?
    @State private var confirmCombine = false
    @State private var combining = false
    var body: some View {
        let ahead = s["ahead"].int, behind = s["behind"].int, base = s["base"].s, mine = s["mine"].int
        let blocked = s["busy"].truthy || s["dirty"].truthy
        Card(title: "Combine your work with the studio's") {
            Label("You commit on \(base); the studio commits on \(s["branch"].s). Combining gives both sides everything.", systemImage: "arrow.triangle.branch")
                .font(.caption).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                branch(s["branch"].s, "Studio's branch", "hammer.fill")
                VStack(spacing: 2) {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.accent)
                    Text("COMBINE").font(.caption2.weight(.bold)).foregroundStyle(Theme.muted)
                }
                branch(base, "Your branch", "person.fill")
            }
            HStack(spacing: 8) {
                Chip(text: behind == 0 ? "studio has all your commits" : "\(behind) of your commits not in studio yet", color: behind == 0 ? Theme.good : Theme.warn)
                if ahead > 0 { Chip(text: "\(ahead) studio commits not in \(base)" + (s["in_progress"].truthy ? " (work in progress)" : ""), color: s["in_progress"].truthy ? Theme.muted : Theme.warn) }
                Spacer()
            }
            if s["busy"].truthy { Text("The studio is working on this app. Combine after it finishes, or pause the work first.").font(.caption).foregroundStyle(Theme.warn) }
            if s["dirty"].truthy {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Blocked: the studio's copy has uncommitted files", systemImage: "pause.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
                    Text("Keep commits them to \(s["branch"].s). Discard removes them after making a backup.").font(.caption).foregroundStyle(Theme.muted)
                    HStack(spacing: 8) {
                        Button { run(.save) } label: { Label("Keep changes", systemImage: "checkmark.circle") }.buttonStyle(Pill(primary: true)).disabled(s["busy"].truthy)
                        Button { confirm = .discard } label: { Label("Discard changes…", systemImage: "trash") }.buttonStyle(Pill()).disabled(s["busy"].truthy)
                    }
                }
            }
            if behind > 0 && ahead == 0 { Text("Fast-forward only, nothing is lost. The studio also does this by itself before each work item.").font(.caption).foregroundStyle(Theme.muted) }
            if ahead > 0 && !s["dirty"].truthy {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose what happens to \(ahead) studio commit\(ahead == 1 ? "" : "s"):").font(.caption.weight(.semibold)).foregroundStyle(s["in_progress"].truthy ? Theme.text : Theme.warn)
                    Label("Keep → Combine & relaunch, or Add studio's work to \(base)", systemImage: "arrow.up.circle").font(.caption).foregroundStyle(Theme.muted)
                    Label("Remove → Throw away studio's work (backup kept)", systemImage: "arrow.uturn.backward.circle").font(.caption).foregroundStyle(Theme.muted)
                    Label("Decide later → Do nothing", systemImage: "clock").font(.caption).foregroundStyle(Theme.muted)
                }.fixedSize(horizontal: false, vertical: true)
            }
            if behind > 0 && ahead > 0 { Text("Send my commits to studio merges \(base) in and keeps the studio's commits; if they conflict, nothing changes.").font(.caption).foregroundStyle(Theme.muted) }
            HStack(spacing: 8) {
                Button { confirmCombine = true } label: { Label(combining ? "Combining…" : "Combine & relaunch…", systemImage: combining ? "hourglass" : "wand.and.stars") }
                    .buttonStyle(Pill(primary: true)).disabled(combining || s["busy"].truthy || (mine == 0 && ahead == 0 && behind == 0 && !s["dirty"].truthy))
                    .help("One click: commit your uncommitted files, merge both branches, then rebuild and relaunch.")
                Text(mine > 0 ? "\(mine) uncommitted file\(mine == 1 ? "" : "s") in your folder" : "Recommended: does every single step below for you").font(.caption).foregroundStyle(mine > 0 ? Theme.warn : Theme.muted)
            }
            .confirmationDialog("Combine \(base) and \(s["branch"].s), then relaunch?", isPresented: $confirmCombine) {
                Button("Combine & relaunch") { combine() }
            } message: {
                Text((mine > 0 ? "1. Commits your \(mine) uncommitted file\(mine == 1 ? "" : "s") to \(base).\n" : "1. Nothing to commit in your folder.\n")
                     + "2. Merges \(base) into \(s["branch"].s). If both only changed a version number, the higher one is kept; any other conflict stops here and the merge is undone.\n"
                     + "3. Brings the studio's commits into \(base) (not pushed).\n4. Rebuilds and relaunches.")
            }
            if !s["base_commits"].arr.isEmpty { commits("New in \(base)", s["base_commits"].strings, behind) }
            if !s["studio_commits"].arr.isEmpty { commits("Only on the studio branch", s["studio_commits"].strings, ahead) }
            Text("Or one step at a time:").font(.caption).foregroundStyle(Theme.muted)
            HStack(spacing: 8) {
                Button { run(.merge) } label: { Label("Send my commits to studio", systemImage: "arrow.left.circle") }
                    .buttonStyle(Pill()).disabled(blocked || behind == 0)
                    .help("Merges \(base) into \(s["branch"].s), so the studio works from your latest commits.")
                Button { run(.deliver) } label: { Label("Add studio's work to \(base)", systemImage: "arrow.right.circle") }
                    .buttonStyle(Pill()).disabled(blocked || ahead == 0)
                    .help("Brings the studio's commits into \(base) in your checkout. Nothing is pushed.")
                Button { confirm = .reset } label: { Label("Throw away studio's work…", systemImage: "arrow.uturn.backward.circle") }
                    .buttonStyle(Pill()).disabled(blocked || ahead == 0)
                    .help("Resets \(s["branch"].s) to \(base). The removed commits are kept in a backup.")
                Button { confirm = .undo } label: { Label("Undo last change…", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(Pill()).disabled(blocked || s["backups"].arr.isEmpty)
                Spacer()
            }
        }
        .confirmationDialog(confirm == .reset ? "Throw away the studio's work on \(s["branch"].s)?" : confirm == .discard ? "Discard uncommitted changes?" : "Undo the last change?",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button(confirm == .reset ? "Throw away" : confirm == .discard ? "Discard" : "Undo", role: .destructive) { if let m = confirm { run(m) }; confirm = nil }
        } message: {
            Text(confirm == .discard ? "The changes are saved in a backup first; Undo last change brings them back as a commit." : confirm == .reset
                 ? "The \(ahead) studio commits not in \(base) leave the branch:\n" + s["studio_commits"].strings.prefix(6).joined(separator: "\n")
                   + "\n\nThey are kept in a backup; Undo last change brings them back."
                 : "The branch goes back to \(s["backups"].strings.first.map { String($0.split(separator: "/").last ?? "") } ?? "the last backup"). The current state is backed up first.")
        }
    }

    func commits(_ title: String, _ list: [String], _ total: Int) -> some View {
        DisclosureGroup("\(title) (\(total))") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(list, id: \.self) { Text($0).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1).textSelection(.enabled) }
                if total > list.count { Text("… \(total - list.count) more").font(.caption).foregroundStyle(Theme.muted) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.caption).foregroundStyle(Theme.text)
    }

    func branch(_ name: String, _ purpose: String, _ icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).foregroundStyle(Theme.accent)
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
            Text(purpose).font(.caption2).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity).padding(8).background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    func run(_ m: Sync.Mode) { let slug = slug; store.act { AppState.sync(slug, m) } }

    func combine() {
        let slug = slug
        combining = true
        store.act({ AppState.combine(slug) }, done: { r in
            guard r["ok"].truthy else { combining = false; return }
            store.act({ try Projects.rebuildRelaunch(slug) }, done: { b in
                combining = false
                if b["relaunch_studio"].truthy {
                    _ = Sh.detach(["/bin/sh", "-c", "sleep 1; /usr/bin/open \"$HOME/Applications/Game Studio.app\""])
                    NSApp.terminate(nil)
                }
            })
        })
    }
}

struct RepoRow: View {
    let r: JSON
    var slug = ""
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: r["locked"].truthy ? "lock" : "folder").foregroundStyle(Theme.accent)
                Text(r["label"].s).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                if r["git"].truthy {
                    Chip(text: r["branch"].s)
                    Chip(text: r["changes"].int == 0 ? "no uncommitted changes" : "\(r["changes"].int) uncommitted", color: r["changes"].int == 0 ? Theme.good : Theme.warn)
                    if r["ahead"].int > 0 { Chip(text: "\(r["ahead"].int) not pushed", color: Theme.warn).help("\(r["ahead"].int) local commits are not on \(r["upstream"].s) yet; run git push to upload them.") }
                    if r["behind"].int > 0 { Chip(text: "\(r["behind"].int) to pull", color: Theme.warn).help("\(r["behind"].int) commits on \(r["upstream"].s) are not here yet; run git pull to get them.") }
                } else { Chip(text: r["exists"].truthy ? "not a git repo" : "missing", color: Theme.warn) }
                Spacer()
                if !r["locked"].truthy && !slug.isEmpty {
                    Button {
                        let slug = slug
                        store.act {
                            let (_, cmd) = try Projects.workspace(slug)
                            let x = Sh.run(cmd, timeout: 30)
                            return ["ok": .bool(x.code == 0), "message": J(x.code == 0 ? "Opened this folder in VS Code, with the studio's MCP tools in the workspace." : "VS Code: \(x.text.cut(200))")]
                        }
                    } label: { Label("Open in VS Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                        .buttonStyle(Pill(primary: true)).disabled(!r["exists"].truthy)
                        .help("Opens this folder in VS Code. Edit and commit here; the studio's tools are available in the workspace.")
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r["path"].s)]) } label: { Label("Show in Finder", systemImage: "folder") }
                    .buttonStyle(Pill()).disabled(!r["exists"].truthy)
            }
            if !r["note"].s.isEmpty { Text(r["note"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            Text(r["path"].s).font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            if !r["head"].s.isEmpty { Text("Last commit: " + r["head"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
            if !r["upstream"].s.isEmpty { Text("Remote branch: " + r["upstream"].s + (r["ahead"].int + r["behind"].int == 0 ? " · in step" : r["ahead"].int > 0 && r["behind"].int == 0 ? " · git push uploads your \(r["ahead"].int) commits" : r["behind"].int > 0 && r["ahead"].int == 0 ? " · git pull fetches \(r["behind"].int) new commits" : " · git pull, then git push")).font(.caption).foregroundStyle(Theme.muted) }
            if r["git"].truthy && r["remotes"].arr.isEmpty { Text("No remote").font(.caption).foregroundStyle(Theme.warn) }
            ForEach(Array(r["remotes"].arr.enumerated()), id: \.offset) { _, m in
                HStack(spacing: 8) {
                    Image(systemName: m["github"].s.isEmpty ? "network" : "globe").foregroundStyle(Theme.muted)
                    Text(m["name"].s).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                    Text(m["github"].s.isEmpty ? m["url"].s : "GitHub · " + m["github"].s).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let u = URL(string: m["web"].s), !m["web"].s.isEmpty {
                        Button { NSWorkspace.shared.open(u) } label: { Label("Open", systemImage: "arrow.up.right.square") }.buttonStyle(Pill())
                    }
                }
            }
        }
    }
}

struct AppPage: View {
    @EnvironmentObject var store: Store
    let app: JSON
    var tune: () -> Void = {}
    @Environment(\.openWindow) private var openWindow
    @State private var showGit = false
    @State private var rebuilding = false
    @State private var confirmDelete = false
    @State private var workOS = ""
    var body: some View {
        let slug = app["slug"].s, models = store.state["models"]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Chip(text: app["kind"].s)
                if app["state"].s != "active" { Chip(text: app["state"].s, color: Theme.warn) }
                Spacer()
                Button {
                    rebuilding = true
                    store.act({ try Projects.rebuildRelaunch(slug) }, done: { result in
                        rebuilding = false
                        if result["relaunch_studio"].truthy {
                            ChatBot.markRestarted()
                            _ = Sh.detach(["/bin/sh", "-c", "sleep 1; /usr/bin/open \"$HOME/Applications/Game Studio.app\""])
                            NSApp.terminate(nil)
                        }
                    })
                } label: { Label(rebuilding ? "Rebuilding…" : "Rebuild & relaunch", systemImage: rebuilding ? "hourglass" : "arrow.clockwise.circle") }
                    .buttonStyle(Pill(primary: true)).disabled(rebuilding)
                    .help("Close the running preview, build the latest code, and launch it again.")
                Button(action: tune) { Label("Tune specialists", systemImage: "person.2.badge.gearshape") }.buttonStyle(Pill())
                if app["state"].s == "paused" {
                    Button { store.act { try Projects.setProjectState(slug, "active"); return ["ok": true, "message": J("Reactivated \(app["name"].s).") ] } }
                        label: { Label("Reactivate", systemImage: "play.circle") }.buttonStyle(Pill())
                    Button { confirmDelete = true } label: { Label("Delete…", systemImage: "trash") }.buttonStyle(Pill())
                } else {
                    Button { store.act { try Projects.setProjectState(slug, "paused"); return ["ok": true, "message": J("Deactivated \(app["name"].s). Its queued work and files were kept.") ] } }
                        label: { Label("Deactivate", systemImage: "pause.circle") }.buttonStyle(Pill())
                }
            }
            let built = app["sync"]["build"]
            if !built.isNull {
                Label(built["current"].truthy ? "This app is built from your folder's current code (\(built["built"].s))."
                      : "This app was built from \(built["built"].s); your folder is now at \(built["folder"].s). Click Rebuild & relaunch.",
                      systemImage: built["current"].truthy ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(built["current"].truthy ? Theme.good : Theme.warn).textSelection(.enabled)
            }
            Text(app["now"].s).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if !app["pipeline"].arr.isEmpty { Pipeline(stages: app["pipeline"].arr) }

            Card(title: "Platforms", component: "apple") {
                if !app["choices"].arr.isEmpty {
                    HStack(spacing: 14) {
                        Text("Build for").foregroundStyle(Theme.muted)
                        ForEach(app["choices"].arr.map { $0 }, id: \.self.description) { c in
                            Toggle(c["name"].s, isOn: Binding(get: { c["on"].truthy }, set: { on in
                                store.act { AppState.setPlatform(slug, c["family"].s, on) }
                            }))
                            .toggleStyle(.switch).controlSize(.mini)
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                    ForEach(Array(app["platforms"].arr.enumerated()), id: \.offset) { _, p in
                        PlatformTile(p: p) { openWindow(id: "platform", value: PlatformRef(slug: slug, family: p["family"].s)) }
                    }
                }
                if app["platforms"].arr.isEmpty && app["choices"].arr.isEmpty { Text("No platforms yet.").foregroundStyle(Theme.muted) }
            }

            let on = app["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s }
            let shown = app["work"].arr.filter { workOS.isEmpty || !on.contains(workOS) || $0["os"].s.isEmpty || $0["os"].s == workOS }
            Card(title: "Work (\(shown.count))") {
                if on.count > 1 {
                    Picker("", selection: $workOS) {
                        Text("All OSes").tag("")
                        ForEach(on, id: \.self) { Label(osNames[$0] ?? $0, systemImage: osIcon($0)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                    .help("Show the work for one OS (work queued for all OSes is always shown)")
                }
                if shown.isEmpty { Text("Nothing queued. Describe what should be done below.").foregroundStyle(Theme.muted) }
                ForEach(Array(shown.enumerated()), id: \.offset) { i, w in
                    if i > 0 { Divider().overlay(Theme.line) }
                    WorkRow(w: w, models: models)
                }
            }

            Card {
                DisclosureGroup(isExpanded: $showGit) {
                    VStack(alignment: .leading, spacing: 14) {
                    Card(title: app["sync"]["adopted"].truthy ? "Where to work" : "App folder") {
                        let next = nextStep(app["sync"])
                        Label(next.0, systemImage: next.1).font(.callout).foregroundStyle(next.2)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Text(app["git_checked"].s.isEmpty ? "Reading git status…" : "Checked \(app["git_checked"].s) · rechecks every minute")
                                .font(.caption).foregroundStyle(Theme.muted)
                            Spacer()
                            Button { store.act { AppState.refreshGit() } } label: { Label("Check now", systemImage: "arrow.clockwise") }
                                .buttonStyle(Pill()).help("Re-reads branch, changes, remotes and studio-vs-base commits for both folders.")
                        }
                        ForEach(Array(app["repos"].arr.enumerated()), id: \.offset) { i, r in
                            if i > 0 { Divider().overlay(Theme.line) }
                            RepoRow(r: r, slug: slug)
                        }
                    }
                    if app["sync"]["adopted"].truthy { SyncCard(slug: slug, s: app["sync"]) }
                    FolderModeCard(slug: slug, separate: app["sync"]["adopted"].truthy, s: app["sync"])
                    }.padding(.top, 8)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.gearshape").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Folders & sync").font(.headline).foregroundStyle(Theme.text)
                            Text("Open your code · see what to do before new work · combine with the studio").font(.caption).foregroundStyle(Theme.muted)
                        }
                        let sy = app["sync"]
                        if sy["adopted"].truthy {
                            if sy["dirty"].truthy { Chip(text: "studio copy has uncommitted files", color: Theme.warn) }
                            if sy["mine"].int > 0 { Chip(text: "\(sy["mine"].int) of your files uncommitted", color: Theme.warn) }
                            if sy["behind"].int > 0 { Chip(text: "\(sy["behind"].int) of your commits not in studio", color: Theme.warn) }
                            if sy["ahead"].int > 0 { Chip(text: "\(sy["ahead"].int) studio commits not in \(sy["base"].s)", color: Theme.warn) }
                            if !sy["dirty"].truthy && sy["mine"].int == 0 && sy["behind"].int == 0 && sy["ahead"].int == 0 { Chip(text: "ready for new work", color: Theme.good) }
                        }
                    }
                }
            }
        }
        .alert("Delete \(app["name"].s) from the studio?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete from Studio", role: .destructive) { store.act { try Projects.delete(slug) } }
        } message: {
            Text("The app disappears from the studio. Its repository and studio history stay on disk; no source files or GitHub repository are deleted.")
        }
    }
}

extension AppPage {
    /// The one thing the owner should do next in Folders & sync: (text, SF symbol, colour).
    func nextStep(_ sy: JSON) -> (String, String, Color) {
        let base = sy["base"].s, mine = sy["mine"].int, behind = sy["behind"].int, ahead = sy["ahead"].int
        let ready = "Ready. To edit yourself, press Open in VS Code. To give the studio new work, type it in the Describe new work box at the bottom of this page."
        guard sy["adopted"].truthy else { return (ready + " You and the studio share this folder, so commit your edits before work runs.", "checkmark.circle.fill", Theme.good) }
        if sy["dirty"].truthy { return ("Before new work: the studio's copy has uncommitted files. Choose Keep changes or Discard changes below.", "exclamationmark.triangle.fill", Theme.warn) }
        if sy["busy"].truthy { return ("The studio is working. Keep editing in your checkout (Open in VS Code); combine when it finishes.", "hammer.fill", Theme.accent) }
        if mine > 0 { return ("You have \(mine) uncommitted file\(mine == 1 ? "" : "s") in your checkout. Press Combine & relaunch (or commit them yourself) so new studio work starts from them.", "exclamationmark.triangle.fill", Theme.warn) }
        if ahead > 0 && !sy["in_progress"].truthy { return ("The studio has \(ahead) finished commit\(ahead == 1 ? "" : "s") that \(base) doesn't have. Press Combine & relaunch to get them into your checkout.", "exclamationmark.triangle.fill", Theme.warn) }
        if behind > 0 { return ("Your \(behind) new commit\(behind == 1 ? "" : "s") on \(base) reach the studio automatically when its next work starts. You can queue work now.", "checkmark.circle.fill", Theme.good) }
        return (ready + " The studio builds it on \(sy["branch"].s).", "checkmark.circle.fill", Theme.good)
    }
}

struct WorkRow: View {
    @EnvironmentObject var store: Store
    let w: JSON, models: JSON
    @Environment(\.openWindow) private var openWindow
    @State private var confirmCancel = false
    var body: some View {
        let id = w["id"].int, st = w["state"].s, open = !["done", "cancelled", "failed"].contains(st)
        let prov = w["provider"].s, providers = models["providers"].arr
        let provInfo = providers.first { $0["name"].s == prov }
        VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
            Text("#\(id)").monospacedDigit().foregroundStyle(Theme.muted).frame(width: 40, alignment: .leading)
            Chip(text: w["kind"].s)
            Label(osNames[w["os"].s] ?? "All OSes", systemImage: osNames[w["os"].s] == nil ? "square.stack.3d.up" : osIcon(w["os"].s))
                .font(.caption).foregroundStyle(osNames[w["os"].s] == nil ? Theme.muted : Theme.accent).fixedSize()
                .help(osNames[w["os"].s].map { "Queued for \($0): shown in its platform window and run with its specialist settings" } ?? "For every OS this app builds for")
            Text(w["title"].s).foregroundStyle(Theme.text).lineLimit(1).textSelection(.enabled).help(w["title"].s)
                .contextMenu { Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(w["title"].s, forType: .string) } }
            Spacer()
            Chip(text: st.replacingOccurrences(of: "_", with: " "), color: Color.result(st == "running" ? "cur" : st))
            if open {
                Choice(label: "", value: prov, options: [""] + providers.map { $0["name"].s }, none: "any provider") { v in
                    store.act { AppState.change("Work #\(id) provider set") { try Models.setWork(id, provider: v, model: nil, effort: w["effort"].s) } }
                }
                Choice(label: "", value: w["model"].s, options: [""] + (provInfo?["models"].strings ?? providers.flatMap { $0["models"].strings }),
                       none: "profile model") { v in
                    store.act { AppState.change("Work #\(id) model set") { try Models.setWork(id, provider: prov, model: v, effort: w["effort"].s) } }
                }
                Choice(label: "", value: w["effort"].s, options: [""] + (provInfo?["efforts"].strings ?? ["low", "medium", "high"]), none: "profile effort") { v in
                    store.act { AppState.change("Work #\(id) effort set") { try Models.setWork(id, provider: prov, model: w["model"].s, effort: v) } }
                }
                if let lim = models["limits"].arr.first(where: { $0["key"].s == "work_token_budget" }) {
                    WorkBudget(id: id, own: w["budget"].optInt, fresh: w["fresh"].int, limit: lim)
                }
                if ["paused", "blocked", "waiting_quota"].contains(st) {
                    Button { store.act { AppState.resumeWork(id) } } label: { Image(systemName: st == "waiting_quota" ? "arrow.clockwise" : "play.fill") }
                        .buttonStyle(.borderless).help(st == "waiting_quota" ? "Retry now (e.g. after changing its provider)" : "Resume: continues where it stopped and starts the studio")
                }
                if ["running", "queued"].contains(st) {
                    Button { store.act { AppState.updateWork(id, action: "pause") } } label: { Image(systemName: "pause.fill") }
                        .buttonStyle(.borderless).help("Pause: stops the agent now; its session is kept so Resume continues it")
                }
                Button { confirmCancel = true } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).help("Cancel this work item")
                    .confirmationDialog("Cancel #\(id)?", isPresented: $confirmCancel) {
                        Button("Cancel work item", role: .destructive) { store.act { AppState.updateWork(id, action: "cancel") } }
                    } message: { Text("The agent stops and the item ends. Commits already on the studio branch stay.") }
                if (w["payload"].str.flatMap(JSON.parse) ?? w["payload"])["by"].s == "owner", ["queued", "waiting_quota", "paused"].contains(st), w["attempts"].int == 0 {
                    Button { store.act { AppState.updateWork(id, action: "remove") } } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Remove: not started yet")
                }
            }
        }
        if !w["run_provider"].s.isEmpty {
            let parts = [w["run_role"].s, w["run_provider"].s, w["run_model"].s, w["run_effort"].s.isEmpty ? "" : "effort \(w["run_effort"].s)",
                         w["tokens"].int > 0 ? "\(fmtTokens(w["tokens"].int)) tokens over \(w["steps"].int) step(s)" : "",
                         w["headroom"].isNull ? "" : "\(Int(w["headroom"].dbl))% \(w["run_provider"].s) quota left"].filter { !$0.isEmpty }
            Text(parts.joined(separator: "  ·  ")).font(.caption).foregroundStyle(Theme.muted).padding(.leading, 48).lineLimit(1).textSelection(.enabled)
        }
        if !w["progress"].s.isEmpty, open {
            Label(w["progress"].s, systemImage: "arrow.triangle.2.circlepath").font(.caption)
                .foregroundStyle(w["progress"].s.contains("last round") ? Theme.bad : Theme.muted).padding(.leading, 48).lineLimit(2).textSelection(.enabled)
                .help("Time worked, how often each step ran, and the fix round against its limit. The run ends by itself at the limit.")
        }
        if !w["wait"].s.isEmpty {
            Text("Waiting for quota \(w["wait"].s)").font(.caption).foregroundStyle(Theme.muted).padding(.leading, 48).lineLimit(2).textSelection(.enabled)
        }
        }
        .font(.callout)
        .controlSize(.small)
        .contentShape(Rectangle())
        .onTapGesture { openWindow(id: "terminal", value: w["id"].int) }
        .help("Click to open this work item's terminal: its live activity, then a shell in the app's folder")
    }
}

/// The prompt box at the bottom of an app page: describe new work, pick its kind, queue it (⌘↩).
struct Composer: View {
    @EnvironmentObject var store: Store
    let slug: String
    var oses: [String] = []
    @State private var title = ""
    @State private var kind = "feature"
    @State private var os = ""
    var body: some View {
        let empty = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            TextField("Describe new work: what should be done?", text: $title, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).font(.body).foregroundStyle(Theme.text)
            HStack {
                Picker("", selection: $kind) { ForEach(["product", "feature", "fix", "qa", "release"], id: \.self) { Text($0) } }
                    .labelsHidden().fixedSize().controlSize(.small)
                if !oses.isEmpty {
                    Picker("", selection: $os) {
                        Text("All OSes").tag("")
                        ForEach(oses, id: \.self) { Text("for \(osNames[$0] ?? $0)").tag($0) }
                    }
                    .labelsHidden().fixedSize().controlSize(.small).help("Marks the work as for one OS, so that OS's specialist settings apply")
                }
                Spacer()
                Button {
                    let t = title, k = kind, o = os
                    title = ""
                    store.act { AppState.enqueue(slug, k, t, os: o) }
                } label: { Label("Queue", systemImage: "arrow.up") }
                    .buttonStyle(Pill(primary: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(empty)
                    .help("Queue this work (⌘↩)")
            }
        }
        .padding(14)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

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
                        Button("Forget") { let id = l["id"].int; store.act { AppState.change("lesson \(id) forgotten") { try Lessons.forget(id) } }; load() }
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

// MARK: - Run settings panel

private struct LocalLearningPanel: View {
    @EnvironmentObject var store: Store
    @State private var report: JSON?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Local learning").font(.headline)
                Spacer()
                Button("Refresh") { refresh() }
            }
            if let report {
                let needs = report["learn"]["needs"], routing = report["learn"]["routing"], shadow = report["shadow"]
                Text("Evidence model · \(needs["enabled"].truthy ? "Enabled" : "Off")").bold()
                Text("Estimates whether a criterion needs a device or human observation using \(needs["seed_examples"].int) seed examples and \(needs["learned_examples"].int) local labels.")
                Text("Routing model · \(routing["enabled"].truthy ? (routing["trained_on"].int > 0 ? "Active" : "Collecting outcomes") : "Off")").bold()
                Text("Learns from verified, rejected and failed routes. Training rows: \(routing["trained_on"].int). Minimum required: \(routing["min_samples"].int).")
                Text("Shadow estimates · \(shadow["enabled"].truthy ? "Recording" : "Off")").bold()
                Text("\(shadow["candidates"].int) candidate predictions across \(shadow["decisions"].int) recorded decisions. These estimates track verification, tokens and duration for later comparison.")
            } else {
                ProgressView()
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { refresh() }
    }

    private func refresh() {
        store.fetch({ ["learn": Learn.status(), "shadow": Adaptive.status()] }) { report = $0 }
    }
}

/// Token profile, each provider's cheap, standard and deep model, and a standing choice per specialist. Per work item choices are in each app's work list.
struct RunSettings: View {
    @EnvironmentObject var store: Store
    @Binding var page: Page
    @State private var manageProviders = false
    var body: some View {
        let m = store.state["models"], providers = m["providers"].arr
        VStack(alignment: .leading, spacing: 0) {
            Text("Run settings").font(.headline).foregroundStyle(Theme.text).padding(16)
            PageOrigins(page: "settings", compact: true).padding(.horizontal, 12).padding(.bottom, 10)
            Divider().overlay(Theme.line)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("The token profile picks the model (cheap, standard or deep) and effort each specialist runs at. A specialist or a single work item can be pinned instead.")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Button { manageProviders = true } label: {
                        Label("Manage providers", systemImage: "cpu")
                    }.buttonStyle(Pill())
                    LocalLearningPanel()
                    ProfilePicker(m: m)
                    TokenLimits(limits: m["limits"].arr)
                    DisclosureGroup("Models per provider") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(providers.enumerated()), id: \.offset) { _, p in
                                Text(p["name"].s).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                                ForEach(m["tiers"].strings, id: \.self) { tier in
                                    Setting(label: tier.capitalized) {
                                        Choice(label: "", value: p["tiers"][tier].s, options: p["models"].strings) { v in
                                            store.act { AppState.change("\(p["name"].s) \(tier) model is \(v)") { try Models.setTier(p["name"].s, tier, v) } }
                                        }
                                    }
                                }
                            }
                        }.padding(.top, 8)
                    }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    Divider().overlay(Theme.line)
                    Text("Specialists can be pinned to a provider, model and effort everywhere, per app, per OS, or per app on one OS.")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Button { page = .specialists } label: { Label("Tune specialists", systemImage: "person.2.badge.gearshape") }
                        .buttonStyle(Pill())
                    Divider().overlay(Theme.line)
                    Button { page = .knowledge } label: { Label("Reliability and memory", systemImage: "brain") }
                        .buttonStyle(Pill()).help("Retries, provider failover and lessons now live on the Knowledge page")
                }
                .padding(16)
                .controlSize(.small)
            }
        }
        .sheet(isPresented: $manageProviders) { ProviderManager().environmentObject(store) }
    }
}

/// Provider lifecycle keeps authentication in the provider's own desktop app/CLI and gives agent runs Studio tools over MCP.
struct ProviderManager: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var removing = ""
    @State private var signingOut = ""
    @State private var adding = false
    @State private var newName = ""
    @State private var adapter = "codex"
    @State private var bin = ""
    @State private var cheap = ""
    @State private var standard = ""
    @State private var deep = ""
    @State private var setup: ProviderSetupPlan?
    @State private var managing: ProviderManagePlan?
    @State private var enableAfterSetup = true
    @State private var authentication: [String: JSON] = [:]
    var body: some View {
        let enabled = Set(store.state["models"]["providers"].arr.map { $0["name"].s })
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Model providers").font(.headline); Spacer(); Button("Done") { dismiss() } }
            Text("Studio uses the provider's locally signed-in desktop app or CLI. Passwords and tokens never enter Studio. Each agent run receives only its role-scoped Studio tools over MCP.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Menu {
                ForEach(Providers.catalog.filter { !Providers.allNames().contains($0) }, id: \.self) { provider in
                    Button("Restore \(provider == "codex" ? "ChatGPT / Codex" : provider.capitalized)") {
                        store.act { AppState.change("\(provider) restored") { Config.set("providers.\(provider).deleted", false) } }
                    }
                }
                Button("Custom provider…") { adding = true }
            } label: { Label("Add provider", systemImage: "plus") }.buttonStyle(Pill(primary: true))
            if adding {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Provider name (for example, work-codex)", text: $newName)
                    Picker("Compatible CLI", selection: $adapter) {
                        Text("Codex-compatible").tag("codex"); Text("Claude Code-compatible").tag("claude"); Text("Gemini-compatible").tag("gemini")
                    }
                    TextField("Absolute CLI executable path", text: $bin)
                    TextField("Cheap model", text: $cheap)
                    TextField("Standard model", text: $standard)
                    TextField("Deep model", text: $deep)
                    HStack {
                        Button("Cancel") { adding = false }.buttonStyle(Pill())
                        Button("Add locally") {
                            let n = newName, a = adapter, b = bin, ms = [cheap, standard, deep]
                            store.act { AppState.change("\(n) provider added") { _ = try Models.addProvider(n, adapter: a, bin: b, models: ms) } }
                            adding = false
                        }.buttonStyle(Pill(primary: true))
                            .disabled(newName.isEmpty || bin.isEmpty || [cheap, standard, deep].contains(where: \.isEmpty))
                    }
                    Text("Use a CLI already authenticated by its desktop app or its own login command. The adapter describes its streaming and MCP command format; no secret is requested or copied.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }.textFieldStyle(.roundedBorder).padding(10).background(Theme.raised).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            ForEach(Providers.allNames(), id: \.self) { provider in
                let status = Providers.localStatus(provider)
                let auth = authentication[provider], signedIn = auth?["authenticated"].truthy == true
                HStack {
                    Image(systemName: signedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(signedIn ? .green : .orange)
                    VStack(alignment: .leading) {
                        Text(provider == "codex" ? "ChatGPT / Codex" : provider == "claude" ? "Claude" : provider).fontWeight(.semibold)
                        Text(signedIn ? "Signed in and ready" : auth == nil && status["available"].truthy ? "Checking sign-in…" : status["available"].truthy ? "Installed; sign in required" : "Install and sign in locally first")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle("Use in Studio", isOn: Binding(get: { enabled.contains(provider) }, set: { want in
                        if want && signedIn { onboard(provider) }
                        else if want { managing = ProviderManagePlan(provider) }
                        else { removing = provider }
                    }))
                    .labelsHidden()
                    .disabled(enabled.contains(provider) && enabled.count == 1)
                    Button("Manage…") { managing = ProviderManagePlan(provider) }
                }.padding(10).background(Theme.rail).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Text("The switch controls whether Studio may use a provider. Turning it off keeps the provider's local login and run history. Studio will not disable the last active provider.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(20).frame(width: 500)
        .onAppear { refreshAuthentication() }
        .sheet(item: $setup, onDismiss: { refreshAuthentication() }) { plan in
            ProviderSetup(plan: plan) {
                if enableAfterSetup { onboard(plan.provider, installedByStudio: plan.install) }
                else if plan.install {
                    store.act { AppState.change("\(plan.provider) CLI installed") {
                        Config.set("providers.\(plan.provider).studio_installed_package", Config.get("security.provider_install.providers.\(plan.provider).package"))
                    } }
                }
                setup = nil
            }.environmentObject(store)
        }
        .sheet(item: $managing) { plan in
            ProviderManageSheet(provider: plan.provider, signedIn: authentication[plan.provider]?["authenticated"].truthy == true, active: enabled.contains(plan.provider), canDisable: !enabled.contains(plan.provider) || enabled.count > 1,
                setup: { install, enable in
                    managing = nil
                    enableAfterSetup = enable
                    DispatchQueue.main.async { setup = ProviderSetupPlan(plan.provider, install: install) }
                }, signOut: {
                    managing = nil
                    signingOut = plan.provider
                }).environmentObject(store)
        }
        .confirmationDialog("Disable \(removing.capitalized)?", isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = "" } })) {
            Button("Disable provider") {
                let p = removing; removing = ""
                store.act { AppState.change("\(p) disabled") {
                    try Models.removeProviderAndDisconnect(p)
                } }
            }
            Button("Cancel", role: .cancel) { removing = "" }
        } message: { Text("New work will stop using it and Studio's MCP connection will be removed. The provider app, local sign-in, settings, and run history remain untouched.") }
        .confirmationDialog("Sign out of \(signingOut.capitalized)?", isPresented: Binding(get: { !signingOut.isEmpty }, set: { if !$0 { signingOut = "" } })) {
            Button("Sign out", role: .destructive) {
                let provider = signingOut; signingOut = ""
                store.act({ AppState.change("\(provider) signed out") { try Models.signOutProvider(provider) } }) { result in
                    if result["ok"].truthy { refreshAuthentication() }
                }
            }
            Button("Cancel", role: .cancel) { signingOut = "" }
        } message: { Text("This clears the provider CLI's local session and disables it in Studio. You will need to sign in again before Studio can use it.") }
    }

    /// Enable inference and configure the provider app/CLI as an owner-MCP client in the same action.
    func onboard(_ provider: String, installedByStudio: Bool = false) {
        store.act { AppState.change("\(provider.capitalized) onboarded with Studio MCP") {
            if installedByStudio {
                Config.set("providers.\(provider).studio_installed_package", Config.get("security.provider_install.providers.\(provider).package"))
            }
            _ = try Models.onboardAndConnect(provider)
        } }
    }

    func refreshAuthentication() {
        for provider in Providers.allNames() {
            store.fetch({ Providers.authenticationStatus(provider) }) { authentication[provider] = $0 }
        }
    }
}

private struct ProviderManagePlan: Identifiable {
    let provider: String
    init(_ provider: String) { self.provider = provider }
    var id: String { provider }
}

private struct ProviderManageSheet: View {
    @Environment(\.dismiss) var dismiss
    let provider: String, signedIn: Bool, active: Bool, canDisable: Bool
    let setup: (Bool, Bool) -> Void
    let signOut: () -> Void
    @State private var install = false
    @State private var enable = true

    init(provider: String, signedIn: Bool, active: Bool, canDisable: Bool, setup: @escaping (Bool, Bool) -> Void, signOut: @escaping () -> Void) {
        self.provider = provider; self.signedIn = signedIn; self.active = active; self.canDisable = canDisable; self.setup = setup; self.signOut = signOut
    }

    var studioInstalled: Bool { !Config.get("providers.\(provider).studio_installed_package").s.isEmpty }
    var builtIn: Bool { Providers.catalog.contains(provider) }
    var providerName: String { provider == "codex" ? "ChatGPT / Codex" : provider.capitalized }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Manage \(provider.capitalized)").font(.headline); Spacer(); Button("Done") { dismiss() } }
            GroupBox("Install and sign in") {
                VStack(alignment: .leading, spacing: 10) {
                    Label(signedIn ? "Signed in to \(providerName)" : "Not signed in to \(providerName)",
                          systemImage: signedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(signedIn ? .green : .orange)
                    Toggle("Install the CLI with Studio", isOn: $install).disabled(!builtIn)
                    Toggle("Allow Studio to use \(providerName) after sign-in", isOn: $enable)
                    Text("This only controls Studio's access. You can still use \(providerName) yourself either way. Provider sign-in is completed in its CLI; Studio never reads or stores the credentials.")
                        .font(.caption).foregroundStyle(Theme.muted)
                    if install {
                        HStack { Spacer(); Button("Install selected") { setup(true, enable) }.buttonStyle(Pill(primary: true)) }
                    } else if !signedIn {
                        HStack { Spacer(); Button("Sign in with selected options") { setup(false, enable) }.buttonStyle(Pill(primary: true)) }
                    }
                }.padding(6)
            }
            GroupBox("Studio availability") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(active ? "This provider is enabled. Use the switch on its row to stop Studio using it." : signedIn ? "This provider is signed in but disabled. Use the switch on its row to let Studio use it." : "This provider is disabled. Sign in with the selected options to enable it.")
                        .font(.caption).foregroundStyle(Theme.muted)
                    if signedIn && provider == "gemini" {
                        Text("Sign out of Gemini from its CLI; it has no supported non-interactive sign-out command.")
                            .font(.caption).foregroundStyle(Theme.muted)
                    } else if signedIn {
                        HStack { Spacer(); Button("Sign out of \(providerName)…", role: .destructive, action: signOut).disabled(active && !canDisable) }
                    }
                }.padding(6)
            }
        }.padding(20).frame(width: 520)
    }
}

/// Editable local trust policy for provider installers. Defaults ship with Studio; overrides live in config.json.
struct SecurityPage: View {
    @EnvironmentObject var store: Store
    @State private var draft = Config.get("security.provider_install")
    @State private var desktopControl = Privacy.desktopEnabled()
    @State private var privacy = Privacy.state()
    @State private var confirmPurge = false
    private let privacyPoll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    @State private var remoteApprovals = Config.get("security.remote.approvals").truthy
    @State private var remoteDiagnostics = Config.get("security.remote.diagnostics").truthy
    @State private var accessibilityGranted = DesktopDrive.accessibilityGranted()
    @State private var screenRecordingGranted = DesktopDrive.screenRecordingGranted()
    @State private var checks: [JSON] = []
    @State private var events: [JSON] = []
    @State private var checking = false
    @State private var confirmDesktop = false
    @State private var confirmSignOut = false
    @State private var showPolicy = false
    @State private var error = ""
    private let providers = ["codex", "claude", "gemini"]

    var body: some View {
        let open = checks.filter { $0["state"].s != "ok" }.count
        let bad = checks.contains { $0["state"].s == "bad" }
        let signedIn = store.state["remote"]["clients"].arr.filter { $0["signed_in"].truthy }.count
        VStack(alignment: .leading, spacing: 16) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: bad ? "exclamationmark.shield.fill" : open > 0 ? "shield.lefthalf.filled" : "checkmark.shield.fill")
                        .font(.system(size: 30)).foregroundStyle(bad ? Theme.bad : open > 0 ? Theme.warn : Theme.good).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(checks.isEmpty ? "Checking…" : bad ? "Action needed" : open > 0 ? "\(open) \(open == 1 ? "setting widens" : "settings widen") access" : "Everything is locked down")
                            .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                        Text("A checkup of what can reach the studio and what its agents may do.").font(.callout).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if checking { ProgressView().controlSize(.small) }
                    Button("Run full checkup") { runCheckup(full: true) }.buttonStyle(Pill()).disabled(checking)
                        .help("Also recomputes the tamper-evident audit log")
                }
                ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                    Divider().overlay(Theme.line)
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: c["state"].s == "ok" ? "checkmark.circle.fill" : c["state"].s == "bad" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(c["state"].s == "ok" ? Theme.good : c["state"].s == "bad" ? Theme.bad : Theme.warn)
                            .accessibilityLabel(c["state"].s == "ok" ? "OK" : c["state"].s == "bad" ? "Problem" : "Review")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c["title"].s).foregroundStyle(Theme.text)
                            Text(c["detail"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if c["id"].s == "files", c["state"].s == "bad" {
                            Button("Fix") { Security.hardenHome(); runCheckup(full: false) }.buttonStyle(Pill(primary: true))
                        }
                    }
                }
            }

            Card(title: "Remote access", component: "remote") {
                Toggle(isOn: Binding(get: { remoteApprovals }, set: { on in
                    remoteApprovals = on
                    change("security.remote.approvals", on, "Remote approvals \(on ? "allowed" : "turned off")")
                })) {
                    settingLabel("Let remote apps approve releases",
                                 "When off, release, signing and upload approvals can only be given on this Mac. Remote apps can still see status and queue work.")
                }.toggleStyle(.switch)
                Divider().overlay(Theme.line)
                Toggle(isOn: Binding(get: { remoteDiagnostics }, set: { on in
                    remoteDiagnostics = on
                    change("security.remote.diagnostics", on, "Remote database queries and logs \(on ? "allowed" : "turned off")")
                })) {
                    settingLabel("Let remote apps query the database and read logs",
                                 "Read-only SQL on every table and the studio's logs, secrets redacted. When off, remote apps still get the diagnostics triage, traces and diagnoses.")
                }.toggleStyle(.switch)
                Divider().overlay(Theme.line)
                HStack {
                    settingLabel(signedIn == 1 ? "1 app is signed in" : "\(signedIn) apps are signed in",
                                 "Signing out removes every remote app's access at once. Each app has to sign in again with a new code.")
                    Spacer()
                    Button("Sign out all apps", role: .destructive) { confirmSignOut = true }.buttonStyle(Pill())
                        .disabled(store.state["remote"]["clients"].arr.isEmpty)
                }
            }
            .confirmationDialog("Sign out every remote app?", isPresented: $confirmSignOut) {
                Button("Sign out all apps", role: .destructive) {
                    store.act({ try Remote.revoke(nil); return ["ok": true, "message": "All remote apps signed out"] }) { _ in runCheckup(full: false) }
                }
            } message: { Text("ChatGPT and other remote apps lose access immediately.") }

            Card(title: "Agent permissions", component: "sandbox") {
                Toggle(isOn: Binding(get: { desktopControl }, set: { on in
                    if on { confirmDesktop = true } else { desktopControl = false; change("security.desktop_control.enabled", false, "Desktop control disabled") }
                })) {
                    settingLabel("Whole-desktop control",
                                 "Off by default. Engineer and QA agents can take screenshots and use the mouse and keyboard across all visible apps. Typed text is redacted from audit logs."
                                 + (privacy["desktop_expires"].optDbl.map { " Turns itself off at \(Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened))." } ?? ""))
                }.toggleStyle(.switch)
                if desktopControl {
                    permission("Accessibility", granted: accessibilityGranted) { _ = DesktopDrive.requestAccessibility(); refreshDesktopPermissions() }
                    permission("Screen Recording", granted: screenRecordingGranted) { _ = DesktopDrive.requestScreenRecording(); refreshDesktopPermissions() }
                }
            }
            .confirmationDialog("Let agents control this Mac?", isPresented: $confirmDesktop) {
                Button("Allow desktop control", role: .destructive) { desktopControl = true; change("security.desktop_control.enabled", true, "Desktop control enabled") }
            } message: { Text("Agents will be able to see everything on screen and click and type in any app, including ones that hold private data. A frame and a Stop button show on every display while they do, protected apps block access while open, and access turns itself off after the time set under Screen privacy.") }

            privacyCard

            Card(title: "Recent security activity") {
                if events.isEmpty { Text("Nothing yet.").foregroundStyle(Theme.muted) }
                ForEach(Array(events.enumerated()), id: \.offset) { _, e in
                    HStack(spacing: 10) {
                        Text(Date(timeIntervalSince1970: e["ts"].dbl).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 130, alignment: .leading)
                        Text(Self.eventName(e["event"].s)).foregroundStyle(e["event"].s.contains("fail") || e["event"].s.contains("reuse") || e["event"].s.contains("blocked") ? Theme.bad : Theme.text)
                        Text(e["detail"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Chip(text: e["actor"].s)
                    }
                }
            }

            Card {
                DisclosureGroup(isExpanded: $showPolicy) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("These values decide exactly which command-line packages Studio trusts. Changes are local to this Mac and take effect on the next verification. A wrong value safely blocks installation.")
                            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        field("Official npm registry", "registry")
                        field("npm executable (blank = auto-detect)", "npm_path")
                        Text("Use an absolute npm path such as /opt/homebrew/bin/npm. The registry must use HTTPS.").font(.caption).foregroundStyle(Theme.muted)
                        ForEach(providers, id: \.self) { provider in
                            Divider().overlay(Theme.line)
                            Text(provider == "codex" ? "ChatGPT / Codex" : provider.capitalized).font(.headline).foregroundStyle(Theme.text)
                            field("Package", "providers.\(provider).package")
                            field("Approved version", "providers.\(provider).version")
                            field("Expected SHA-512", "providers.\(provider).integrity", axis: .vertical)
                            field("Official repository", "providers.\(provider).repository")
                            field("Approved publisher", "providers.\(provider).publisher")
                        }
                        if !error.isEmpty { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.bad) }
                        HStack {
                            Button("Restore audited defaults") { draft = Config.defaults().at("security.provider_install"); error = "" }.buttonStyle(Pill())
                            Spacer()
                            Button("Save install policy") { save() }.buttonStyle(Pill(primary: true))
                        }
                    }.padding(.top, 10)
                } label: {
                    settingLabel("Provider installation policy", "Advanced: the pinned packages, versions and checksums Studio is allowed to install.")
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .onAppear { runCheckup(full: false) }
        .onReceive(privacyPoll) { _ in
            DispatchQueue.global(qos: .utility).async {
                let s = Privacy.state()
                DispatchQueue.main.async { privacy = s; desktopControl = s["desktop"].truthy }
            }
        }
    }

    /// Screen privacy: who is using the screen right now (with Stop), the time box, screenshot retention and protected apps.
    @ViewBuilder var privacyCard: some View {
        let session = privacy["session"], shots = privacy["screenshots"].int
        Card(title: "Screen privacy", component: "security") {
            HStack(spacing: 10) {
                Image(systemName: session.isNull ? "eye.slash" : "eye.fill").foregroundStyle(session.isNull ? Theme.muted : Theme.warn).accessibilityHidden(true)
                settingLabel(session.isNull ? "No agent is using the screen" : "In use now by \(session["who"].s)",
                             session.isNull ? "While an agent views or controls the screen, an orange frame surrounds every display and a banner with a Stop button stays on top. This indicator cannot be turned off, and Control-Option-Command-Period stops access from any app."
                                 : (session["mode"].s == "desktop" ? "Viewing and controlling the whole desktop" : "Testing \(session["project"].s) with the mouse and keyboard")
                                     + " since \(Date(timeIntervalSince1970: session["started"].dbl).formatted(date: .omitted, time: .shortened)).")
                if !session.isNull {
                    Button("Stop", role: .destructive) { privacyAct("Screen access stopped") { Privacy.stop() } }.buttonStyle(Pill(primary: true))
                        .help("Ends the session, turns whole-desktop control off and pauses app testing for 10 minutes")
                }
            }
            if let until = privacy["stopped_until"].optDbl {
                HStack {
                    Label("You stopped screen access. App testing is paused until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened)).", systemImage: "pause.circle.fill")
                        .foregroundStyle(Theme.warn)
                    Spacer()
                    Button("Resume now") { privacyAct("App testing can use the screen again") { Privacy.resume() } }.buttonStyle(Pill())
                }
            }
            Divider().overlay(Theme.line)
            HStack {
                settingLabel("Turn whole-desktop control off automatically", "Access ends this long after you enable it, so it is never left on by accident.")
                Picker("Turn whole-desktop control off automatically", selection: Binding(get: { privacy["session_minutes"].int }, set: { n in
                    privacyAct("Auto-off updated") { try Privacy.setSessionMinutes(n) }
                })) {
                    Text("After 15 minutes").tag(15); Text("After 1 hour").tag(60); Text("After 8 hours").tag(480); Text("Never").tag(0)
                }.labelsHidden().frame(width: 170)
            }
            Divider().overlay(Theme.line)
            HStack {
                settingLabel("Keep whole-desktop screenshots", "Screenshots of your desktop can show private content. \(shots == 0 ? "None are stored." : "\(shots) stored (\(ByteCountFormatter.string(fromByteCount: Int64(privacy["screenshot_bytes"].int), countStyle: .file))).") Screenshots of the apps you build are kept as test evidence.")
                Picker("Keep whole-desktop screenshots", selection: Binding(get: { privacy["keep_days"].int }, set: { n in
                    privacyAct("Screenshot retention updated") { try Privacy.setKeepDays(n) }
                })) {
                    Text("Delete after use").tag(0); Text("1 day").tag(1); Text("7 days").tag(7); Text("30 days").tag(30)
                }.labelsHidden().frame(width: 170)
                Button("Delete all", role: .destructive) { confirmPurge = true }.buttonStyle(Pill()).disabled(shots == 0)
            }
            Divider().overlay(Theme.line)
            HStack(alignment: .top) {
                settingLabel("Protected apps", "Agents cannot see or control the screen while one of these apps has a window open. Add your bank, mail or messaging apps.")
                Button("Add app…") { addProtectedApp() }.buttonStyle(Pill())
            }
            ForEach(privacy["protected_apps"].strings, id: \.self) { id in
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    Text(Self.appName(id)).foregroundStyle(Theme.text)
                    Text(id).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { privacyAct("\(Self.appName(id)) is no longer protected") { try Privacy.protect(id, false) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Remove \(Self.appName(id)) from protected apps")
                }
            }
        }
        .confirmationDialog("Delete every stored desktop screenshot?", isPresented: $confirmPurge) {
            Button("Delete all", role: .destructive) { privacyAct("Desktop screenshots deleted") { Privacy.purgeScreenshots(all: true) } }
        } message: { Text("This cannot be undone. The audit log keeps the record of what agents did.") }
    }

    static func appName(_ bundleId: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? bundleId.split(separator: ".").last.map(String.init) ?? bundleId
    }

    func privacyAct(_ message: String, _ work: @escaping () throws -> Void) {
        store.act({ try work(); return ["ok": true, "message": J(message)] }) { _ in privacy = Privacy.state(); desktopControl = privacy["desktop"].truthy; runCheckup(full: false) }
    }

    func addProtectedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Protect"
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        privacyAct("Protected apps updated") { for id in ids { try Privacy.protect(id, true) } }
    }

    static func eventName(_ event: String) -> String {
        ["remote.signin": "Remote app signed in", "remote.signin_failed": "Wrong sign-in code", "remote.register": "Remote app registered",
         "remote.revoke": "Remote access revoked", "remote.start": "Remote access started", "remote.stop": "Remote access stopped",
         "remote.refresh_reuse": "Stolen-token check signed an app out", "remote.approval_blocked": "Remote approval blocked",
         "security.change": "Security setting changed", "approval.via_dialog": "Approval answered"][event]
            ?? event.replacingOccurrences(of: ".", with: ": ").replacingOccurrences(of: "_", with: " ")
    }

    func settingLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(Theme.text)
            Text(detail).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    func change(_ key: String, _ on: Bool, _ message: String) {
        store.act({ Config.set(key, .bool(on)); return ["ok": true, "message": J(message)] }) { _ in runCheckup(full: false) }
    }

    func runCheckup(full: Bool) {
        if full { checking = true }
        DispatchQueue.global(qos: .userInitiated).async {
            let rows = Security.checkup(verifyAudit: full), recent = Security.events()
            DispatchQueue.main.async {
                // Keep the last audit-chain result when a quick refresh skips that check.
                let audit = checks.first { $0["id"].s == "audit" }
                checks = full || audit == nil ? rows : Array(rows.prefix(1)) + [audit!] + rows.dropFirst()
                events = recent
                if full { checking = false }
            }
        }
    }

    @ViewBuilder func field(_ label: String, _ path: String, axis: Axis = .horizontal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            TextField(label, text: binding(path), axis: axis).font(.system(.callout, design: path.contains("integrity") ? .monospaced : .default))
        }
    }

    @ViewBuilder func permission(_ name: String, granted: Bool, request: @escaping () -> Void) -> some View {
        HStack {
            Label("\(name): \(granted ? "Allowed" : "Not allowed in System Settings")", systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Theme.good : Theme.warn)
            Spacer()
            if !granted { Button("Request…", action: request).buttonStyle(Pill()) }
        }
    }

    func refreshDesktopPermissions() {
        accessibilityGranted = DesktopDrive.accessibilityGranted()
        screenRecordingGranted = DesktopDrive.screenRecordingGranted()
    }

    func binding(_ path: String) -> Binding<String> {
        Binding(get: { draft.at(path).s }, set: { value in
            func put(_ node: JSON, _ keys: ArraySlice<Substring>) -> JSON {
                var result: JSON = .object(node.obj); let key = String(keys.first!)
                result[key] = keys.count == 1 ? J(value) : put(node[key], keys.dropFirst())
                return result
            }
            draft = put(draft, path.split(separator: ".")[...])
        })
    }

    func save() {
        var problems: [String] = []
        let registry = draft["registry"].s
        if URL(string: registry)?.scheme != "https" || !registry.hasSuffix("/") { problems.append("Registry must be an HTTPS URL ending in /.") }
        let npm = draft["npm_path"].s
        if !npm.isEmpty && (!npm.hasPrefix("/") || !FileManager.default.isExecutableFile(atPath: npm)) { problems.append("npm path must be an executable absolute path.") }
        for provider in providers {
            let p = draft["providers"][provider]
            if !Rx("^@[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$").test(p["package"].s) { problems.append("\(provider): invalid package name.") }
            if !Rx("^[0-9A-Za-z.+_-]+$").test(p["version"].s) { problems.append("\(provider): invalid version.") }
            if !Rx("^sha512-[A-Za-z0-9+/=]+$").test(p["integrity"].s) { problems.append("\(provider): invalid SHA-512 integrity value.") }
            if p["repository"].s.isEmpty || p["publisher"].s.isEmpty { problems.append("\(provider): repository and publisher are required.") }
        }
        guard problems.isEmpty else { error = problems.joined(separator: " "); return }
        error = ""
        let value = draft
        store.act({ Config.set("security.provider_install", value); return ["ok": true, "message": "Install policy saved"] }) { _ in runCheckup(full: false) }
    }
}

/// Discloses every local change before launch, then follows the interactive setup to completion.
private struct ProviderSetup: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let plan: ProviderSetupPlan
    let finish: () -> Void
    @State private var started = false
    @State private var terminalOpened = false
    @State private var installFinished = false
    @State private var commandFinished = false
    @State private var signInFinished = false
    @State private var cliFound = false
    @State private var checkingAuth = false
    @State private var downloaded = false
    @State private var verified = false
    @State private var evidence: JSON = [:]
    @State private var evidenceError = ""
    @State private var marker = ""
    let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Set up \(plan.provider.capitalized)").font(.headline); Spacer(); Button("Close") { dismiss() } }
            if !started {
                Text("Review what will happen").font(.title3.weight(.semibold))
                if plan.install {
                    detail("Package", plan.package)
                    if evidence["ok"].truthy {
                        detail("Pinned version", evidence["version"].s)
                        detail("npm executable", evidence["npm"].s)
                        detail("Official registry", evidence["registry"].s)
                        detail("Official source", evidence["repository"].s)
                        detail("Approved publisher", evidence["publisher"].s)
                        detail("Expected SHA-512", evidence["integrity"].s)
                        detail("Registry signatures", "\(evidence["signatures"].int) present; package and dependencies must pass npm audit signatures")
                        detail("Build provenance", evidence["provenance"].truthy ? "Published and available for npm provenance verification" : "Not published by this provider; registry signatures and pinned hash are required")
                    } else if !evidenceError.isEmpty {
                        Text(evidenceError).font(.caption).foregroundStyle(.red)
                        Button("Retry verification") { loadEvidence() }.buttonStyle(Pill())
                    } else { ProgressView("Checking official npm metadata…") }
                    detail("Installed files", plan.packagePath)
                    detail("Command-line executable", plan.executablePath)
                } else {
                    Text("No software will be installed or changed by Studio.").foregroundStyle(Theme.muted)
                }
                detail("Terminal command", plan.command)
                detail("Sign-in data", "Saved by the provider CLI in its own user configuration—not read or stored by Studio")
                if plan.provider == "gemini" {
                    Text("Studio uses Gemini CLI’s manual authentication mode: Terminal shows the sign-in URL instead of relying on automatic browser consent. Google browser approval alone may still not complete individual-account sign-in. If Terminal says its Gemini Code Assist client is no longer supported, choose “Use Gemini API Key” or “Vertex AI” there instead.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("Terminal will remain visible for prompts and consent. npm may request permission if its global directory is protected.")
                    .font(.caption).foregroundStyle(Theme.muted)
                HStack { Spacer(); Button("Cancel") { dismiss() }; Button(plan.install ? "Verify, install and continue" : "Continue to sign in") { start() }.buttonStyle(Pill(primary: true)).disabled(plan.install && !evidence["ok"].truthy) }
            } else {
                Text("Live progress").font(.title3.weight(.semibold))
                step("Reviewed setup details", done: true, active: false)
                step("Opened Terminal", done: terminalOpened, active: !terminalOpened)
                if plan.install {
                    step("Downloaded pinned package with install scripts disabled", done: downloaded, active: terminalOpened && !downloaded)
                    step("Matched approved SHA-512 and verified registry signatures", done: verified, active: downloaded && !verified && !commandFinished)
                }
                if plan.install { step("Installed \(plan.package)", done: installFinished, active: terminalOpened && !installFinished) }
                step("Completed provider sign-in", done: signInFinished, active: terminalOpened && (!plan.install || installFinished) && !commandFinished)
                step("Found \(plan.executablePath)", done: cliFound, active: signInFinished && !cliFound)
                step("Enabled provider and connected Studio tools", done: false, active: signInFinished && cliFound)
                if terminalOpened && !commandFinished { Text("Waiting for the Terminal command to finish…").font(.caption).foregroundStyle(Theme.muted) }
                if signInFinished && cliFound { HStack { Spacer(); Button("Finish onboarding") { finish() }.buttonStyle(Pill(primary: true)) } }
                else if commandFinished && !signInFinished {
                    Text(plan.provider == "gemini"
                         ? "Gemini sign-in did not complete. Studio used manual authentication because Gemini CLI could not obtain browser consent. If Google then rejects its Gemini Code Assist client for individual accounts, retry and choose “Use Gemini API Key” or “Vertex AI” in Terminal."
                         : "Setup did not complete. Review the error in Terminal, then close this window and retry.")
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                else if commandFinished { Text("The command ended, but the CLI is not on Studio's PATH yet. Restart Studio after correcting the npm global PATH.").font(.caption).foregroundStyle(.orange) }
            }
        }
        .padding(20).frame(width: 560)
        .onAppear {
            loadEvidence()
        }
        .onReceive(poll) { _ in
            guard started else { return }
            downloaded = !plan.install || FileManager.default.fileExists(atPath: marker + ".download")
            verified = !plan.install || FileManager.default.fileExists(atPath: marker + ".verified")
            installFinished = !plan.install || FileManager.default.fileExists(atPath: marker + ".install")
            let loginExited = FileManager.default.fileExists(atPath: marker + ".login")
            commandFinished = FileManager.default.fileExists(atPath: marker + ".done")
            let status = Providers.localStatus(plan.provider)
            cliFound = status["available"].truthy
            if loginExited && !signInFinished && !checkingAuth {
                checkingAuth = true
                store.fetch({ Providers.authenticationStatus(plan.provider) }) {
                    signInFinished = $0["authenticated"].truthy
                    checkingAuth = false
                }
            }
        }
    }

    func start() {
        marker = FileManager.default.temporaryDirectory.appendingPathComponent("game-studio-provider-\(UUID().uuidString)").path
        started = true
        terminalOpened = store.setupProvider(plan, evidence: evidence, marker: marker)
    }

    func loadEvidence() {
        guard plan.install else { return }
        evidence = [:]; evidenceError = ""
        store.fetch({ try plan.evidence() }) { result in
            if result["ok"].truthy { evidence = result }
            else { evidenceError = result["error"].s.isEmpty ? "Package verification failed." : result["error"].s }
        }
    }

    @ViewBuilder func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(label).font(.caption.weight(.semibold)); Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
    }

    func step(_ text: String, done: Bool, active: Bool) -> some View {
        Label(text, systemImage: done ? "checkmark.circle.fill" : active ? "circle.dotted" : "circle")
            .foregroundStyle(done ? .green : active ? .primary : Theme.muted)
    }
}

/// Retries, provider failover, lessons and research parallelism (config keys call_retry, failover, lessons, research_parallel).
struct ReliabilitySettings: View {
    @EnvironmentObject var store: Store
    @State private var tick = 0                                  // re-read config after a change
    var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 8) {
            Text("Reliability and memory").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Text("Brief glitches retry the same call; a limited or failing provider hands the call to another provider's matching model.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            flag("Switch provider when limited", "failover.enabled")
            flag("Also switch when a call fails", "failover.on_failure")
            number("Retries per call", "call_retry.attempts", ["0", "1", "2", "3", "5"])
            number("Research topics at once", "research_parallel", ["1", "2", "3", "4"])
            number("Lessons per prompt (0 = off)", "lessons.k", ["0", "1", "2", "3", "5"])
        }
    }
    func flag(_ label: String, _ key: String) -> some View {
        Setting(label: label) {
            Toggle("", isOn: Binding(get: { Config.get(key).truthy }, set: { v in
                store.act { AppState.change("\(label): \(v ? "on" : "off")") { Config.set(key, .bool(v)) } }; tick += 1
            })).labelsHidden().toggleStyle(.switch)
        }
    }
    func number(_ label: String, _ key: String, _ opts: [String]) -> some View {
        Setting(label: label) {
            Choice(label: "", value: String(Config.get(key).int), options: opts) { v in
                store.act { AppState.change("\(label): \(v)") { Config.set(key, .int(Int(v) ?? 0)) } }; tick += 1
            }
        }
    }
}

let osNames = ["ios": "iOS", "ipados": "iPadOS", "macos": "macOS"]

/// Token profile choice (Run settings and the Specialists page): sets each specialist's model strength and effort, debug rounds and lessons at once.
struct ProfilePicker: View {
    @EnvironmentObject var store: Store
    let m: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Token profile").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Picker("", selection: Binding(get: { m["profile"].s }, set: { v in
                if !v.isEmpty, v != m["profile"].s { store.act { AppState.change("Token profile: \(v)") { try Models.setProfile(v) } } }
            })) {
                ForEach(m["profiles"].strings, id: \.self) { Text($0.capitalized).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(["efficiency": "Fewest tokens: research, planning, QA and release on the cheap model, engineering on standard; lower effort, 2 debug rounds, 1 lesson per prompt.",
                  "balanced": "Default: research and release on the cheap model, planning, engineering and QA on standard; 3 debug rounds, 3 lessons per prompt.",
                  "performance": "Best results: planning and engineering on the deep model, research, QA and release on standard; higher effort, 4 debug rounds, 5 lessons per prompt."][m["profile"].s]
                 ?? "Custom: an effort, or a specialist's model or effort, was set by hand. Picking a profile resets those; provider choices and per-app or per-OS settings are kept.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Token limits as sliders (config keys from Models.limits): the default budget per work item, debug rounds and lessons per prompt.
/// A value is saved when the slider is released.
struct TokenLimits: View {
    let limits: [JSON]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Token limits").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Text("A work item stops as blocked before a step that would pass its budget (fresh tokens, cached reads not counted). Each item can get its own budget from its gauge button.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(limits, id: \.["key"].s) { LimitSlider(limit: $0) }
        }
    }
}

struct LimitSlider: View {
    @EnvironmentObject var store: Store
    let limit: JSON
    @State private var value: Double?                            // set while dragging
    var body: some View {
        let key = limit["key"].s, now = value ?? Double(limit["value"].int)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(limit["label"].s).font(.callout).foregroundStyle(Theme.muted)
                Spacer()
                Text(limitText(key, Int(now))).font(.callout.monospacedDigit()).foregroundStyle(Theme.text)
            }
            Slider(value: Binding(get: { now }, set: { value = $0 }),
                   in: Double(limit["min"].int)...Double(limit["max"].int), step: Double(limit["step"].int)) { editing in
                guard !editing, let v = value else { return }
                let n = Int(v)
                if n != limit["value"].int { store.act { AppState.change("\(limit["label"].s): \(limitText(key, n))") { try Models.setLimit(key, n) } } }
                value = nil
            }.help(limit["unit"].s)
        }
    }
}

func limitText(_ key: String, _ n: Int) -> String {
    key == "work_token_budget" ? (n == 0 ? "no cap" : fmtTokens(n)) : key == "lessons.max_chars" ? "\(n) chars" : n == 0 && key == "lessons.k" ? "off" : "\(n)"
}

/// One work item's token budget: a slider over the same range as the default, or back to the default.
struct WorkBudget: View {
    @EnvironmentObject var store: Store
    let id: Int, own: Int?, fresh: Int, limit: JSON
    @State private var shown = false
    @State private var value = 0.0
    var body: some View {
        let def = limit["value"].int, cap = own ?? def
        Button { value = Double(cap); shown = true } label: {
            Image(systemName: own == nil ? "gauge.with.dots.needle.33percent" : "gauge.with.dots.needle.67percent")
        }
        .buttonStyle(.borderless).foregroundStyle(own == nil ? Theme.muted : Theme.accent)
        .help("Token budget: \(fmtTokens(fresh)) of \(cap == 0 ? "no cap" : fmtTokens(cap)) fresh tokens spent" + (own == nil ? " (default)" : " (set for this item)"))
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Budget for #\(id)").font(.headline)
                    Spacer()
                    Text(limitText("work_token_budget", Int(value))).monospacedDigit()
                }
                Slider(value: $value, in: Double(limit["min"].int)...Double(max(limit["max"].int, cap)), step: Double(limit["step"].int))
                Text("Spent \(fmtTokens(fresh)) fresh tokens. Default for all work: \(limitText("work_token_budget", def)). A budget-blocked item continues when resumed.")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Use default") { save(nil) }.disabled(own == nil)
                    Spacer()
                    Button("Save") { save(Int(value)) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14).frame(width: 300)
        }
    }
    func save(_ v: Int?) {
        shown = false
        store.act { AppState.change("Work #\(id) budget: \(v.map { limitText("work_token_budget", $0) } ?? "default")") { try Models.setWorkBudget(id, v) } }
    }
}

/// Which settings a Specialists page edits: everywhere (both empty), one app, one OS, or one app on one OS.
struct Scope: Equatable {
    var app = "", os = ""
    var key: String { Models.scope(app: app, os: os) }
}

/// Specialists page: pick where the settings apply (app, OS), then set provider, model and effort per specialist.
/// Every field left on "inherit" falls through to the next, broader level, and the page says what that resolves to.
struct SpecialistsPage: View {
    @EnvironmentObject var store: Store
    @Binding var scope: Scope
    var body: some View {
        let m = store.state["models"], apps = store.state["apps"].arr
        let appName = apps.first { $0["slug"].s == scope.app }?["name"].s ?? scope.app
        let osList = scope.app.isEmpty ? m["oses"].strings
            : (apps.first { $0["slug"].s == scope.app }?["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s } ?? m["oses"].strings)
        VStack(alignment: .leading, spacing: 16) {
            Text("Specialists").font(.system(size: 26, weight: .medium))
            Text("Choose where your settings apply, then pin a provider, model or effort per specialist. The most specific setting wins: work item › app on an OS › app › OS › everywhere › token profile. A model or effort pinned everywhere makes the profile Custom.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            Card { ProfilePicker(m: m) }

            Card {
                HStack(spacing: 14) {
                    Text("Applies to").foregroundStyle(Theme.muted)
                    Choice(label: "", value: scope.app, options: [""] + apps.map { $0["slug"].s }, none: "All apps",
                           names: Dictionary(apps.map { ($0["slug"].s, $0["name"].s) }) { a, _ in a }) { scope.app = $0 }
                    Text("on").foregroundStyle(Theme.muted)
                    Choice(label: "", value: scope.os, options: [""] + osList, none: "All OSes", names: osNames) { scope.os = $0 }
                    Spacer()
                    Chip(text: scopeTitle(appName), color: Theme.accent, filled: true)
                }
                .onChange(of: scope.app) { if !scope.os.isEmpty && !osList.contains(scope.os) { scope.os = "" } }
                let custom = m["scoped"].obj.keys.sorted()
                if !custom.isEmpty {
                    HStack(spacing: 6) {
                        Text("Customised:").font(.caption).foregroundStyle(Theme.muted)
                        ForEach(custom, id: \.self) { k in
                            let sc = parse(k)
                            Button { scope = sc } label: {
                                Chip(text: scopeTitle(apps.first { $0["slug"].s == sc.app }?["name"].s ?? sc.app, sc) + " (\(m["scoped"][k].obj.count))",
                                     color: sc == scope ? Theme.accent : Theme.muted, filled: sc == scope)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            SpecialistTuner(m: m, scope: scope)
            CustomAgentBuilder(tools: m["tools"])
            ToolAssignments(tools: m["tools"])
        }
    }

    func scopeTitle(_ appName: String, _ sc: Scope? = nil) -> String {
        let sc = sc ?? scope, os = osNames[sc.os] ?? sc.os
        switch (sc.app.isEmpty, sc.os.isEmpty) {
        case (true, true): return "Everywhere"
        case (true, false): return "All apps on \(os)"
        case (false, true): return appName
        default: return "\(appName) on \(os)"
        }
    }

    func parse(_ key: String) -> Scope {
        var sc = Scope()
        for part in key.split(separator: "|") {
            if part.hasPrefix("app:") { sc.app = String(part.dropFirst(4)) } else if part.hasPrefix("os:") { sc.os = String(part.dropFirst(3)) }
        }
        return sc
    }
}

/// Role-scoped Studio tool permissions.  Drag a tool onto a specialist to make
/// it available in that specialist's next MCP session; drop it on the pool to
/// remove it.  The server still caps every role to its built-in safe toolset.
struct ToolAssignments: View {
    @EnvironmentObject var store: Store
    let tools: JSON
    @State private var poolTarget = false

    var body: some View {
        let catalog = tools["catalog"].strings, roles = tools["roles"].arr
        Card(title: "Agent tools", component: "roles") {
            Text("Drag a Studio tool to a specialist to enable it. Drag an enabled tool back here to remove it. Changes apply to future agent runs.")
                .font(.caption).foregroundStyle(Theme.muted)
            FlowLayout(spacing: 6) {
                ForEach(catalog, id: \.self) { tool in
                    ToolChip(tool: tool, enabled: false, description: tools["descriptions"][tool].s)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(poolTarget ? Theme.accent.opacity(0.18) : Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
            .dropDestination(for: String.self) { values, _ in
                for value in values { disable(value) }
                return !values.isEmpty
            } isTargeted: { poolTarget = $0 }

            ForEach(Array(roles.enumerated()), id: \.offset) { _, role in
                let available = Set(role["available"].strings), enabled = role["tools"].strings
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(label(role["specialist"].s)).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                        Text(role["role"].s).font(.caption).foregroundStyle(Theme.muted)
                    }
                    FlowLayout(spacing: 6) {
                        ForEach(enabled, id: \.self) { ToolChip(tool: $0, enabled: true, sourceRole: role["role"].s,
                                                               description: tools["descriptions"][$0].s) }
                    }
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised.opacity(0.55)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    .dropDestination(for: String.self) { values, _ in
                        let accepted = values.map(toolName).filter { available.contains($0) }
                        accepted.forEach { set(role["role"].s, $0, true) }
                        return !accepted.isEmpty
                    }
                }
            }
        }
    }

    func set(_ role: String, _ tool: String, _ enabled: Bool) {
        store.act { AppState.change("\(enabled ? "Enabled" : "Removed") \(tool) for \(role)") { try MCPServer.setTool(role, tool, enabled: enabled) } }
    }
    func toolName(_ value: String) -> String { value.split(separator: "|", maxSplits: 1).last.map(String.init) ?? value }
    func disable(_ value: String) {
        let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
        if parts.count == 2 { set(parts[0], parts[1], false) }
    }
    func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ").capitalized }
}

struct ToolChip: View {
    let tool: String, enabled: Bool
    var sourceRole: String? = nil
    var description = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tool).font(.caption.monospaced().weight(.semibold)).foregroundStyle(enabled ? Theme.text : Theme.muted)
            Text(description.isEmpty ? "No description available." : description)
                .font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
            .padding(8).frame(width: 220, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(enabled ? Theme.accent.opacity(0.20) : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(enabled ? Theme.accent.opacity(0.7) : Theme.line))
            .draggable(sourceRole.map { "\($0)|\(tool)" } ?? tool)
            .help(description.isEmpty ? tool : description)
    }
}

/// Builds an owner-defined specialist from one reviewed role and a subset of that role's tools.
/// Palette items show their meaning and support both click and drag for accessibility.
struct CustomAgentBuilder: View {
    @EnvironmentObject var store: Store
    let tools: JSON
    @State private var name = ""
    @State private var details = ""
    @State private var role = ""
    @State private var selected = Set<String>()
    @State private var roleTarget = false
    @State private var toolTarget = false
    @State private var newRoleName = ""
    @State private var newRoleDetails = ""
    @State private var reviewedRole = ""
    @State private var roleTools = Set<String>()
    @State private var inspected: Instruction?

    var body: some View {
        let roleNames = tools["roles"].arr.map { $0["role"].s }
        let available = Set(tools["roles"].arr.first { $0["role"].s == role }?["available"].strings ?? [])
        VStack(spacing: 14) {
        Card(title: "Create a role") {
            Text("Name a reusable role, describe it, and limit it to tools from one reviewed role. It can never expand that role's safety boundary.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Role name", text: $newRoleName).textFieldStyle(.roundedBorder)
                TextField("Role responsibility", text: $newRoleDetails).textFieldStyle(.roundedBorder)
            }
            Picker("Reviewed role", selection: $reviewedRole) {
                Text("Choose a role").tag("")
                ForEach(["research", "planning", "engineer", "qa", "release"], id: \.self) { r in Text(label(r)).tag(r) }
            }
            let reviewTools = Set(tools["roles"].arr.first { $0["role"].s == reviewedRole }?["available"].strings ?? [])
            if !reviewedRole.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(reviewTools.sorted(), id: \.self) { tool in
                        PaletteItem(name: tool, description: tools["descriptions"][tool].s, selected: roleTools.contains(tool))
                            .onTapGesture { if roleTools.contains(tool) { roleTools.remove(tool) } else { roleTools.insert(tool) }; inspectTool(tool) }
                    }
                }
            }
            HStack { Spacer(); Button("Create role") { createRole() }.buttonStyle(Pill(primary: true))
                .disabled(newRoleName.trimmed.isEmpty || newRoleDetails.trimmed.isEmpty || reviewedRole.isEmpty || roleTools.isEmpty) }
            if !tools["custom_roles"].arr.isEmpty {
                Divider(); Text("Your roles").font(.callout.weight(.semibold))
                ForEach(tools["custom_roles"].arr, id: \.description) { r in
                    HStack { VStack(alignment: .leading, spacing: 2) {
                        Text(r["name"].s).font(.callout.weight(.semibold)); Text(r["description"].s).font(.caption).foregroundStyle(Theme.muted)
                        Text("Based on \(label(r["base_role"].s)) · \(r["tools"].strings.joined(separator: ", "))").font(.caption2).foregroundStyle(Theme.muted)
                    }; Spacer(); Button { removeRole(r["id"].s) } label: { Image(systemName: "trash") }.buttonStyle(.borderless) }
                }
            }
        }
        Card(title: "Create your own agent") {
            Text("Name the agent and assign it one built-in or custom role, then select the capabilities it needs.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Agent name", text: $name).textFieldStyle(.roundedBorder)
                TextField("What this agent is responsible for", text: $details).textFieldStyle(.roundedBorder)
            }
            Text("Roles").font(.callout.weight(.semibold))
            FlowLayout(spacing: 8) {
                ForEach(roleNames, id: \.self) { r in
                    PaletteItem(name: roleName(r), description: roleDescription(r), selected: role == r)
                        .draggable("role|\(r)").onTapGesture { chooseRole(r); inspectRole(r) }
                }
            }
            dropBox(title: role.isEmpty ? "Drop a role here" : label(role),
                    description: role.isEmpty ? "The role sets the agent's purpose and maximum safe tool set." : roleDescription(role),
                    targeted: roleTarget)
                .dropDestination(for: String.self) { values, _ in
                    guard let value = values.first, value.hasPrefix("role|") else { return false }
                    chooseRole(String(value.dropFirst(5))); return true
                } isTargeted: { roleTarget = $0 }

            if !role.isEmpty {
                Text("Tools available to this role").font(.callout.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 8)], spacing: 8) {
                    ForEach(available.sorted(), id: \.self) { tool in
                        PaletteItem(name: tool, description: tools["descriptions"][tool].s, selected: selected.contains(tool))
                            .draggable("tool|\(tool)").onTapGesture { toggle(tool); inspectTool(tool) }
                    }
                }
                dropBox(title: selected.isEmpty ? "Drop tools here" : selected.sorted().joined(separator: ", "),
                        description: selected.isEmpty ? "Add only the capabilities this agent needs." : "\(selected.count) tool\(selected.count == 1 ? "" : "s") selected. Click a selected tool above to remove it.",
                        targeted: toolTarget)
                    .dropDestination(for: String.self) { values, _ in
                        let added = values.compactMap { $0.hasPrefix("tool|") ? String($0.dropFirst(5)) : nil }.filter { available.contains($0) }
                        selected.formUnion(added); return !added.isEmpty
                    } isTargeted: { toolTarget = $0 }
            }
            HStack {
                Button("Create agent") { create() }.buttonStyle(Pill(primary: true))
                    .disabled(name.trimmed.isEmpty || details.trimmed.isEmpty || role.isEmpty || selected.isEmpty)
                Spacer()
            }
            if !tools["custom_agents"].arr.isEmpty {
                Divider()
                Text("Your agents").font(.callout.weight(.semibold))
                ForEach(tools["custom_agents"].arr, id: \.description) { agent in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(agent["name"].s).font(.callout.weight(.semibold))
                            Text(agent["description"].s).font(.caption).foregroundStyle(Theme.muted)
                            Text("\(roleName(agent["base_role"].s)) · \(agent["tools"].strings.joined(separator: ", "))")
                                .font(.caption2).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button { remove(agent["id"].s) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Delete this custom agent")
                    }
                }
            }
        }
        .sheet(item: $inspected) { item in
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text(item.title).font(.headline); Spacer(); Button("Done") { inspected = nil } }
                Text(item.kind).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                ScrollView { Text(item.text).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }.padding(20).frame(width: 620, height: 420)
        }
        }
    }

    func dropBox(title: String, description: String, targeted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
            Text(description).font(.caption).foregroundStyle(Theme.muted)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? Theme.accent.opacity(0.18) : Theme.raised.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(targeted ? Theme.accent : Theme.line))
    }
    func chooseRole(_ value: String) { if role != value { role = value; selected = [] } }
    func createRole() {
        store.act { AppState.change("Created custom role \(newRoleName.trimmed)") {
            _ = try MCPServer.saveCustomRole(name: newRoleName, description: newRoleDetails, baseRole: reviewedRole, tools: roleTools.sorted())
        } }
        newRoleName = ""; newRoleDetails = ""; reviewedRole = ""; roleTools = []
    }
    func removeRole(_ id: String) { store.act { AppState.change("Deleted custom role") { try MCPServer.deleteCustomRole(id) } } }
    func toggle(_ tool: String) { if selected.contains(tool) { selected.remove(tool) } else { selected.insert(tool) } }
    func create() {
        store.act { AppState.change("Created custom agent \(name.trimmed)") {
            _ = try MCPServer.saveCustomAgent(name: name, description: details, baseRole: role, tools: selected.sorted())
        } }
        name = ""; details = ""; role = ""; selected = []
    }
    func remove(_ id: String) { store.act { AppState.change("Deleted custom agent") { try MCPServer.deleteCustomAgent(id) } } }
    func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ").capitalized }
    func roleName(_ value: String) -> String { tools["custom_roles"].arr.first { $0["id"].s == value }?["name"].s ?? label(value) }
    func roleDescription(_ value: String) -> String { tools["custom_roles"].arr.first { $0["id"].s == value }?["description"].s ?? tools["role_descriptions"][value].s }
    func inspectTool(_ value: String) { inspected = Instruction(title: value, kind: "Tool instructions", text: tools["tool_instructions"][value].s) }
    func inspectRole(_ value: String) {
        if let custom = tools["custom_roles"].arr.first(where: { $0["id"].s == value }) {
            let base = custom["base_role"].s
            inspected = Instruction(title: custom["name"].s, kind: "Custom role instructions", text: custom["description"].s + "\n\nReviewed-role instructions:\n" + tools["role_instructions"][base].s)
        } else { inspected = Instruction(title: label(value), kind: "Role instructions", text: tools["role_instructions"][value].s) }
    }
}

private struct Instruction: Identifiable {
    let title: String, kind: String, text: String
    var id: String { kind + title }
}

struct PaletteItem: View {
    let name: String, description: String, selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
            Text(description).font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.accent.opacity(0.2) : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Theme.accent : Theme.line))
            .help(description)
    }
}

/// One provider at a time (dropdown): x = model (weakest → strongest), y = effort. Drag a specialist's name onto a cell to pin it there;
/// solid chip = pinned here, outlined = inherited. Right-click a chip to reset it.
struct SpecialistTuner: View {
    @EnvironmentObject var store: Store
    let m: JSON, scope: Scope
    @State private var prov = ""
    @State private var newModel = ""
    struct Spot { let name: String, provider: String, model: String, effort: String, pinned: Bool }

    var body: some View {
        let specs = m["specialists"].arr.map { $0["name"].s }, spots = specs.map(spot)
        let providers = m["providers"].arr, cur = prov.isEmpty ? (providers.first?["name"].s ?? "") : prov
        let p = providers.first { $0["name"].s == cur } ?? [:]
        let chip = { (i: Int) -> GraphChip in let sp = spots[i]
            return GraphChip(name: sp.name, label: label(sp.name), pinned: sp.pinned, color: dotColor(i), tier: m["specialists"].arr[i]["tier"].s) }
        Card {
            HStack {
                Picker("Provider", selection: Binding(get: { cur }, set: { prov = $0 })) {
                    ForEach(providers.map { $0["name"].s }, id: \.self) { Text($0.capitalized).tag($0) }
                }.fixedSize()
                Spacer()
                Text("Drag a name onto a cell: right = stronger model, up = more effort. Solid = pinned here; right-click to reset.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            ProviderGraph(models: ModelVersions.ordered(p["models"].strings), efforts: p["efforts"].strings,
                          chips: spots.indices.filter { spots[$0].provider == cur }.map { (spots[$0].model, spots[$0].effort, chip($0)) },
                          drop: { n, mo, e in set(n, cur, mo, e) }, reset: { set($0, "", "", "") })
            HStack {
                TextField("Add a model version for \(cur.capitalized), e.g. a newer release", text: $newModel).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                Button("Add") { let mo = newModel.trimmingCharacters(in: .whitespaces); guard !mo.isEmpty else { return }; newModel = ""
                    store.act { AppState.change("\(cur) model \(mo) added") { try Models.add(cur, mo) } } }.disabled(newModel.isEmpty)
            }
            let others = spots.indices.filter { spots[$0].provider != cur }
            if !others.isEmpty {
                Text("On other providers (drag in to move)").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                FlowRow(others.map { i in AnyView(chip(i).contextMenu { if spots[i].pinned { Button("Reset: inherit here") { set(spots[i].name, "", "", "") } } }
                    .help("\(spots[i].provider) · \(short(spots[i].model, spots[i].provider)) · \(spots[i].effort)")) })
            }
        }
    }

    func dotColor(_ i: Int) -> Color { Color(hue: Double(i) * 0.618033 .truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.85) }

    /// Where a specialist effectively runs at this scope, and whether that is pinned here.
    func spot(_ name: String) -> Spot {
        let s = m["specialists"].arr.first { $0["name"].s == name } ?? [:], tier = s["tier"].s
        let here = scope.key.isEmpty ? s : m["scoped"][scope.key][name]
        func pick(_ k: String) -> String { let v = here[k].s; return v.isEmpty ? (inherited(name, k) ?? "") : v }
        let providers = m["providers"].arr
        var prov = pick("provider")
        if prov.isEmpty { prov = providers.first?["name"].s ?? "" }
        let info = providers.first { $0["name"].s == prov }
        var model = pick("model")
        if model.isEmpty || !(info?["models"].strings.contains(model) ?? false) { model = info?["tiers"][tier].s ?? "" }
        var effort = pick("effort")
        if effort.isEmpty { effort = m["effort"][tier].s }
        let pinned = !(here["provider"].s.isEmpty && here["model"].s.isEmpty && here["effort"].s.isEmpty)
        return Spot(name: name, provider: prov, model: model, effort: effort, pinned: pinned)
    }

    func set(_ name: String, _ p: String, _ mo: String, _ e: String) {
        let sc = scope, what = p.isEmpty ? "reset" : "set to \(p) \(mo) at \(e) effort"
        store.act { AppState.change("\(label(name)) \(what)") { try Models.setSpecialist(name, provider: p, model: mo, effort: e, app: sc.app, os: sc.os) } }
    }

    func inherited(_ name: String, _ k: String) -> String? {
        let sc = m["scoped"], global = m["specialists"].arr.first { $0["name"].s == name } ?? [:]
        var levels: [JSON] = []
        if !scope.app.isEmpty && !scope.os.isEmpty {
            levels += [sc[Models.scope(app: scope.app, os: nil)][name], sc[Models.scope(app: nil, os: scope.os)][name]]
        }
        if !scope.key.isEmpty { levels.append(global) }
        return levels.lazy.compactMap { $0[k].str }.first { !$0.isEmpty }
    }

    func label(_ n: String) -> String { n.replacingOccurrences(of: "_", with: " ").capitalized }
    func short(_ model: String, _ prov: String) -> String {
        shortModel(model, m["providers"].arr.first { $0["name"].s == prov }?["models"].strings ?? [])
    }
}

/// Drop the prefix all of a provider's models share ("gpt-5.6-luna" → "luna").
func shortModel(_ n: String, _ models: [String]) -> String {
    guard models.count > 1, var pre = models.first else { return n }
    for x in models { while !x.hasPrefix(pre) { pre.removeLast() } }
    let r = n.hasPrefix(pre) ? String(n.dropFirst(pre.count)) : n
    return r.isEmpty ? n : r
}

/// Wraps views onto as many lines as needed.
struct FlowRow: View {
    let items: [AnyView]
    init(_ items: [AnyView]) { self.items = items }
    var body: some View { FlowLayout { ForEach(items.indices, id: \.self) { items[$0] } } }
}
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity; var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews { let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > w { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); maxX = max(maxX, x) }
        return CGSize(width: min(maxX, w), height: y + rowH)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, rowH: CGFloat = 0
        for v in subviews { let s = v.sizeThatFits(.unspecified)
            if x > b.minX && x + s.width > b.maxX { x = b.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .unspecified); x += s.width + spacing; rowH = max(rowH, s.height) }
    }
}

/// A provider's models across versions: columns go weakest → strongest family (the provider's list order), then oldest → newest version.
enum ModelVersions {
    /// "gpt-5.6-luna" → ("gpt-luna", [5, 6]); "claude-opus-5-5" → ("claude-opus", [5, 5]); "opus" → ("opus", []).
    static func split(_ n: String) -> (String, [Int]) {
        var fam: [String] = [], ver: [Int] = []
        for part in n.split(separator: "-") {
            let bits = part.split(separator: "."), nums = bits.compactMap { Int($0) }
            if !nums.isEmpty && nums.count == bits.count { ver += nums } else { fam.append(String(part)) }
        }
        return (fam.joined(separator: "-"), ver)
    }
    static func ordered(_ models: [String]) -> [String] {
        let fams = models.map { split($0).0 }
        func rank(_ f: String) -> Int { fams.firstIndex(of: f) ?? 0 }
        return models.enumerated().sorted { a, b in
            let (fa, va) = split(a.element), (fb, vb) = split(b.element)
            if rank(fa) != rank(fb) { return rank(fa) < rank(fb) }
            return va == vb ? a.offset < b.offset : va.lexicographicallyPrecedes(vb)
        }.map { $0.element }
    }
    /// Short family plus version, e.g. "luna 5.6", "opus 5.5"; the full name shows on hover.
    static func label(_ n: String, _ models: [String]) -> String {
        let (f, v) = split(n), fam = shortModel(f, Array(Set(models.map { split($0).0 })).sorted())
        return v.isEmpty ? fam : "\(fam) \(v.map(String.init).joined(separator: "."))"
    }
}

/// A specialist's full name as a draggable chip.
struct GraphChip: View {
    let name: String, label: String, pinned: Bool, color: Color
    var tier = ""
    var body: some View {
        Text(label).font(.caption).foregroundStyle(pinned ? Color.black : Theme.text).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(pinned ? color : Theme.bg)).overlay(Capsule().stroke(color, lineWidth: 1.5))
            .help(label + (pinned ? " (pinned here; \(tier) model otherwise)" : " (inherited; \(tier) model)")).draggable(name)
    }
}

/// One provider's graph; each cell grows to hold every specialist name placed in it. Drop a name on a cell to move it there.
struct ProviderGraph: View {
    let models: [String], efforts: [String]
    let chips: [(String, String, GraphChip)]        // model, effort, chip
    let drop: (String, String, String) -> Void      // specialist, model, effort
    let reset: (String) -> Void
    @State private var target: String?
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(efforts.reversed(), id: \.self) { e in
                    GridRow {
                        Text(e).font(.caption).foregroundStyle(Theme.muted).padding(.trailing, 6).gridColumnAlignment(.trailing)
                        ForEach(models, id: \.self) { mo in
                            let key = mo + "|" + e, here = chips.filter { $0.0 == mo && ($0.1 == e || (!efforts.contains($0.1) && e == efforts[efforts.count / 2])) }
                            FlowLayout(spacing: 4) {
                                ForEach(here, id: \.2.name) { c in c.2.contextMenu { if c.2.pinned { Button("Reset: inherit here") { reset(c.2.name) } } } }
                            }
                            .padding(6).frame(minWidth: 260, maxWidth: 260, minHeight: 110, alignment: .topLeading)
                            .background(Theme.accent.opacity(target == key ? 0.25 : 0.04 + 0.18 * level(mo, e)))
                            .overlay(Rectangle().stroke(Theme.line, lineWidth: 0.5))
                            .dropDestination(for: String.self) { names, _ in names.forEach { drop($0, mo, e) }; return !names.isEmpty }
                                isTargeted: { if $0 { target = key } else if target == key { target = nil } }
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(models, id: \.self) { n in
                        Text(ModelVersions.label(n, models)).font(.callout).foregroundStyle(Theme.text).lineLimit(2)
                            .multilineTextAlignment(.center).frame(width: 260).padding(.top, 4).help(n)
                    }
                }
            }.padding(8)
        }.frame(minHeight: 420, idealHeight: 720, maxHeight: 900)
    }
    func level(_ mo: String, _ e: String) -> Double {
        let i = Double(models.firstIndex(of: mo) ?? 0), j = Double(efforts.firstIndex(of: e) ?? 0)
        return (i / Double(max(models.count - 1, 1)) + j / Double(max(efforts.count - 1, 1))) / 2
    }
}

// MARK: - Per-OS window with an interactive flow chart

struct PlatformRef: Codable, Hashable { var slug: String, family: String }

func osIcon(_ fam: String) -> String { ["ios": "iphone", "ipados": "ipad", "macos": "macbook"][fam] ?? "shippingbox" }

/// A platform on the app page: icon, progress, summary. Click opens that OS's window.
struct PlatformTile: View {
    let p: JSON
    let open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: osIcon(p["family"].s)).font(.title2).foregroundStyle(Theme.accent)
                    Text(p["name"].s).font(.headline).foregroundStyle(Theme.text)
                    Spacer()
                    Image(systemName: "arrow.up.forward.app").foregroundStyle(hover ? Theme.accent : Theme.muted)
                }
                ProgressView(value: Double(p["pct"].int), total: 100).tint(Color.result(p["state"].s))
                Text("Checks: " + p["summary"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                Text("Work: " + p["work"].s).font(.caption).foregroundStyle(p["open"].int > 0 ? Theme.text : Theme.muted).lineLimit(1)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(hover ? Theme.raised : Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(hover ? Theme.accent.opacity(0.5) : Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open the \(p["name"].s) window")
    }
}

/// One node in the flow chart.
struct FlowNode: Identifiable, Equatable {
    let id: String, lane: Int, title: String, state: String, detail: String, when: String
    var code: JSON = .null
    var work = 0
    var key = ""
    var loop = false        // the Fix step: drawn under the row with arrows back into it
}

/// The window for one OS of one app: a Work items tab and a Checks tab, each a clickable flow chart, plus an inspector and actions.
struct PlatformWindow: View {
    @EnvironmentObject var store: Store
    let ref: PlatformRef
    @State private var selected: String?
    @State private var zoom = 1.0
    @State private var hover: String?
    @State private var tab = "work"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let app = store.state["apps"].arr.first { $0["slug"].s == ref.slug } ?? [:]
        let p = app["platforms"].arr.first { $0["family"].s == ref.family } ?? [:]
        let nodes = flow(app, p)
        let sel = nodes.first { $0.id == selected }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: osIcon(ref.family)).font(.system(size: 28)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(app["name"].s) · \(p["name"].str ?? ref.family)").font(.title2.weight(.medium)).foregroundStyle(Theme.text)
                    Text(p["summary"].s).font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                Picker("", selection: $tab) {
                    Text("Work items").tag("work")
                    Text("Checks").tag("checks")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: tab) { selected = nil }
                Spacer()
                Gauge(value: Double(p["pct"].int), in: 0...100) { EmptyView() } currentValueLabel: { Text("\(p["pct"].int)%") }
                    .gaugeStyle(.accessoryCircularCapacity).tint(Color.result(p["state"].s))
                HStack(spacing: 4) {
                    Button { zoom = max(0.6, zoom - 0.15) } label: { Image(systemName: "minus.magnifyingglass") }
                    Button { zoom = 1 } label: { Text("\(Int(zoom * 100))%").monospacedDigit().frame(width: 40) }
                    Button { zoom = min(1.8, zoom + 0.15) } label: { Image(systemName: "plus.magnifyingglass") }
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
            .padding(18)
            Divider().overlay(Theme.line)

            if app.isNull || p.isNull {
                Text("This OS is no longer built for this app.").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Group {
                        if tab == "work" { workLanes(app, nodes) } else { lane("Checks on \(p["name"].s)", nodes.filter { $0.lane == 1 }) }
                    }
                    .padding(24)
                    .scaleEffect(zoom, anchor: .topLeading)
                    .frame(minWidth: 0, alignment: .topLeading)
                }
                .background(dots)
                .gesture(MagnifyGesture().onChanged { zoom = min(1.8, max(0.6, $0.magnification)) })
                Divider().overlay(Theme.line)
                inspector(sel, app: app, p: p).frame(height: 150)
            }
        }
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(minWidth: 760, minHeight: 460)
        .navigationTitle("\(app["name"].s) · \(p["name"].str ?? ref.family)")
    }

    static let closed = ["done", "cancelled"]

    /// Work items for this OS, one lane each: the current one, then waiting ones in the order they start, then the last 3 finished.
    func lanes(_ app: JSON) -> [JSON] {
        let all = app["work"].arr.filter { $0["os"].s.isEmpty || $0["os"].s == ref.family }
        let open = all.filter { !Self.closed.contains($0["state"].s) }.sorted { a, b in
            if a["current"].truthy != b["current"].truthy { return a["current"].truthy }
            return a["priority"].int != b["priority"].int ? a["priority"].int > b["priority"].int : a["id"].int < b["id"].int
        }
        return open + all.filter { Self.closed.contains($0["state"].s) }.prefix(3)
    }

    /// Workflow steps of each work item (its own lane, so one item never looks like another restarting), then this OS's checks.
    func flow(_ app: JSON, _ p: JSON) -> [FlowNode] {
        let stages = lanes(app).flatMap { w -> [FlowNode] in
            let id = w["id"].int, head = "#\(id) \(w["title"].s.cut(120))"
            let fix = w["loop"], fixing = fix["state"].s.hasPrefix("cur")
            let loop = fix.isNull || (fix["state"].s == "none" && Self.closed.contains(w["state"].s)) ? [] :     // a finished item that never needed a fix has no cycle to show
                [FlowNode(id: "w\(id)-fix", lane: 0, title: fix["label"].s, state: fix["state"].s,
                          detail: [head, fix["note"].s, fix["state"].s == "cur stuck" ? w["blocker"].s : ""].filter { !$0.isEmpty }.joined(separator: "\n"),
                          when: fix["ran"].s, code: fix["code"], work: id, key: "debug", loop: true)]
            return loop + w["pipeline"].arr.enumerated().compactMap { i, s in
                var st = s["state"].s
                if st == "skip" && !w["current"].truthy { return nil }           // skipped steps only clutter the other lanes
                if fixing && st.hasPrefix("cur") { st = "todo" }                 // the item is in Fix now; this step runs again after it
                let extra = st == "cur stuck" ? w["blocker"].s : st == "cur" && !w["wait"].s.isEmpty ? "Waiting for quota \(w["wait"].s)" : ""
                return FlowNode(id: "w\(id)-\(i)", lane: 0, title: s["label"].s, state: st,
                                detail: [head, s["note"].s, extra].filter { !$0.isEmpty }.joined(separator: "\n"), when: s["ran"].s, code: s["code"], work: id, key: s["code"]["key"].s)
            }
        }
        let checks = p["steps"].arr.enumerated().map { i, s in
            FlowNode(id: "c\(i)", lane: 1, title: s["label"].s, state: s["result"].s, detail: s["note"].s, when: s["when"].s, code: s["code"])
        }
        return stages + checks
    }

    var dots: some View {
        Canvas { ctx, size in
            for x in stride(from: 0.0, to: size.width, by: 22) {
                for y in stride(from: 0.0, to: size.height, by: 22) {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.07)))
                }
            }
        }
    }

    func lane(_ title: String, _ nodes: [FlowNode]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted)
            if nodes.isEmpty { Text("Nothing yet").foregroundStyle(Theme.muted) }
            row(nodes)
        }
    }

    static let nodeW = 150.0, nodeH = 98.0, gap = 34.0

    /// The steps left to right; the Fix step sits under Build and test with arrows into and out of it (the graph has a cycle).
    func row(_ all: [FlowNode]) -> some View {
        let nodes = all.filter { !$0.loop }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(nodes.enumerated()), id: \.element.id) { i, n in
                    if i > 0 { connector(from: nodes[i - 1], to: n) }
                    node(n)
                }
            }
            if let fix = all.first(where: { $0.loop }), let v = nodes.firstIndex(where: { $0.key == "verify" }) {
                fixLoop(fix, x: Double(v) * (Self.nodeW + Self.gap), qa: v + 1 < nodes.count && nodes[v + 1].key == "qa")
            }
        }
    }

    /// Fix under the row: Build and test → Fix when checks fail, Independent QA → Fix on findings, Fix → Build and test again.
    func fixLoop(_ fix: FlowNode, x: Double, qa: Bool) -> some View {
        let used = fix.state != "none", c = used ? Color.result(fix.state).opacity(0.8) : Theme.muted.opacity(0.6)
        let top = 30.0, left = x + 92, mid = top + Self.nodeH / 2, qx = x + Self.nodeW + Self.gap + 75
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var p = Path()
                func arrow(_ pts: [CGPoint]) {
                    p.addLines(pts)
                    let e = pts[pts.count - 1], f = pts[pts.count - 2], dx = (e.x - f.x).sign == .minus ? -1.0 : e.x == f.x ? 0 : 1, dy = (e.y - f.y).sign == .minus ? -1.0 : e.y == f.y ? 0 : 1
                    p.addLines([CGPoint(x: e.x - 6 * dx - 4 * dy, y: e.y - 6 * dy - 4 * dx), e, CGPoint(x: e.x - 6 * dx + 4 * dy, y: e.y - 6 * dy + 4 * dx)])
                }
                func label(_ t: String, _ at: CGPoint) { ctx.draw(Text(t).font(.caption2).foregroundStyle(Theme.muted), at: at, anchor: .leading) }
                arrow([CGPoint(x: x + 30, y: 0), CGPoint(x: x + 30, y: mid), CGPoint(x: left, y: mid)]); label("fails", CGPoint(x: x + 36, y: mid - 10))
                arrow([CGPoint(x: x + 120, y: top), CGPoint(x: x + 120, y: 1)]); label("test again", CGPoint(x: x + 128, y: top / 2))
                if qa {
                    arrow([CGPoint(x: qx, y: 0), CGPoint(x: qx, y: mid), CGPoint(x: left + Self.nodeW, y: mid)]); label("findings", CGPoint(x: qx + 6, y: mid - 10))
                }
                ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: 2, lineJoin: .round, dash: used ? [] : [4, 4]))
            }
            node(fix).padding(.leading, left).padding(.top, top)
        }
        .frame(width: qx + 70, height: top + Self.nodeH, alignment: .topLeading)
    }

    /// One lane per work item: number, kind, title and state, then its own workflow steps. Finished items are dimmed.
    func workLanes(_ app: JSON, _ nodes: [FlowNode]) -> some View {
        let items = lanes(app)
        return VStack(alignment: .leading, spacing: 16) {
            Text("WORK ITEMS").font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted)
            ForEach(items.map { ($0["id"].int, $0) }, id: \.0) { id, w in
                let st = w["state"].s
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("#\(id)").monospacedDigit().foregroundStyle(Theme.muted)
                        Chip(text: w["kind"].s)
                        Text(w["title"].s).font(.callout.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                            .frame(maxWidth: 560, alignment: .leading).help(w["title"].s)
                        Chip(text: st.replacingOccurrences(of: "_", with: " "), color: Color.result(st == "running" ? "cur" : st))
                        if !w["when"].s.isEmpty { Text(w["when"].s).font(.caption2).foregroundStyle(Theme.muted) }
                    }
                    row(nodes.filter { $0.work == id })
                }
                .opacity(Self.closed.contains(st) ? 0.6 : 1)
            }
            // nudge when nothing is open: an empty next task, prefilled with the obvious one
            if !items.contains(where: { !Self.closed.contains($0["state"].s) }) { NextTaskCard(slug: ref.slug, family: ref.family) }
        }
    }

    func connector(from a: FlowNode, to b: FlowNode) -> some View {
        let done = ["done", "pass"].contains(a.state)
        return ZStack {
            Rectangle().fill(done ? Theme.good.opacity(0.6) : Theme.line).frame(width: Self.gap, height: 2)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(done ? Theme.good : Theme.muted).offset(x: 12)
        }
        .frame(width: Self.gap, height: Self.nodeH)
    }

    func icon(_ st: String) -> String {
        switch st {
        case "done", "pass": return "checkmark.circle.fill"
        case "fail", "cur stuck": return "exclamationmark.triangle.fill"
        case "cur", "partial": return "circle.dotted.circle"
        case "skip": return "minus.circle"
        default: return "circle"
        }
    }

    func node(_ n: FlowNode) -> some View {
        let on = selected == n.id, hv = hover == n.id, c = Color.result(n.state)
        return Button { selected = on ? nil : n.id } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon(n.state)).foregroundStyle(c)
                        .symbolEffect(.pulse, isActive: n.state == "cur")
                    Text(n.state == "none" ? "not run" : n.state.replacingOccurrences(of: "cur stuck", with: "stuck").replacingOccurrences(of: "cur", with: "now"))
                        .font(.caption2.weight(.semibold)).foregroundStyle(c)
                }
                Text(n.title).font(.callout.weight(.medium)).foregroundStyle(n.state == "skip" ? Theme.muted : Theme.text)
                    .lineLimit(2).multilineTextAlignment(.leading).frame(width: 130, alignment: .leading)
                if !n.when.isEmpty { Text(n.when).font(.caption2).foregroundStyle(Theme.muted) }
            }
            .padding(10)
            .frame(width: Self.nodeW, height: Self.nodeH, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? c.opacity(0.18) : hv ? Theme.raised : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? c : hv ? c.opacity(0.6) : Theme.line, lineWidth: on ? 2 : 1))
            .scaleEffect(hv && !on ? 1.03 : 1)
            .animation(.easeOut(duration: 0.12), value: hv)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 ? n.id : (hover == n.id ? nil : hover) }
    }

    @ViewBuilder
    func inspector(_ n: FlowNode?, app: JSON, p: JSON) -> some View {
        let os = p["name"].s
        HStack(alignment: .top, spacing: 16) {
            if let n = n {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: icon(n.state)).foregroundStyle(Color.result(n.state))
                        Text(n.title).font(.headline).foregroundStyle(Theme.text)
                        Chip(text: n.lane == 0 ? "workflow" : "check", color: Theme.accent)
                    }
                    Text(n.detail.isEmpty ? "No details recorded yet." : n.detail).font(.callout).foregroundStyle(Theme.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    if !n.code.isNull, n.state != "skip", n.state != "none", n.state != "todo" {
                        Button { openWindow(id: "code", value: CodeRef(slug: ref.slug, title: "\(app["name"].s) · \(n.title)", ref: n.code.dump())) }
                            label: { Label("View code", systemImage: "chevron.left.forwardslash.chevron.right") }.buttonStyle(Pill())
                    }
                    if n.lane == 1 {
                        if n.state == "fail" {
                            Button { queue("fix", "Fix on \(os): \(n.title) failing — \(n.detail.prefix(140))", app) } label: { Label("Queue a fix", systemImage: "wrench.and.screwdriver") }
                                .buttonStyle(Pill(primary: true))
                        }
                        Button { queue("qa", "Re-check on \(os): \(n.title)", app) } label: { Label(n.state == "none" ? "Run this check" : "Re-run check", systemImage: "arrow.clockwise") }
                            .buttonStyle(Pill(primary: n.state == "none"))
                    } else if n.state == "skip", let wid = n.code["work"].optInt, !n.code["key"].s.isEmpty {
                        Button { store.act { AppState.runStep(wid, n.code["key"].s) } } label: { Label("Run this step", systemImage: "play.fill") }
                            .buttonStyle(Pill(primary: true)).help("Queue a new work item that starts at \(n.title) and continues from there")
                    } else if n.state == "cur stuck" {
                        Text("Needs your decision: see Home in the main window.").font(.caption).foregroundStyle(Theme.warn)
                    }
                }
            } else {
                Label("Click a step in the chart to see its details and actions. Pinch or use the zoom buttons; scroll to pan.", systemImage: "hand.tap")
                    .foregroundStyle(Theme.muted)
                Spacer()
            }
        }
        .padding(18)
        .background(Theme.rail)
    }

    func queue(_ kind: String, _ title: String, _ app: JSON) {
        let slug = app["slug"].s, os = ref.family
        store.act { AppState.enqueue(slug, kind, title, os: os) }
    }
}

// MARK: - Code behind a chart step

struct CodeRef: Codable, Hashable { var slug: String, title: String, ref: String }

/// Commits, changed files and a coloured diff for one chart step, plus its log and what the agent reported.
struct CodeWindow: View {
    @EnvironmentObject var store: Store
    let ref: CodeRef
    @State private var data: JSON = .null
    @State private var tab = "Diff"
    @State private var commit: String?                 // short sha filter
    @State private var file: String?                   // path filter

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ref.title).font(.title3.weight(.medium)).foregroundStyle(Theme.text)
                    Text("\(data["title"].s)  ·  \(data["commits"].arr.count) commit(s), \(data["files"].arr.count) file(s)").font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Picker("", selection: $tab) { ForEach(["Diff", "Log", "Agent"], id: \.self) { Text($0) } }.pickerStyle(.segmented).frame(width: 220).labelsHidden()
                Button { open("Xcode", file) } label: { Label("Xcode", systemImage: "hammer") }.buttonStyle(Pill())
                Button { open("Visual Studio Code", file) } label: { Label("VS Code", systemImage: "curlybraces") }.buttonStyle(Pill())
            }
            .padding(14)
            Divider().overlay(Theme.line)
            if data.isNull {
                ProgressView("Reading the repository…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !data["error"].s.isEmpty {
                Text(data["error"].s).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    sidebar.frame(width: 270)
                    Divider().overlay(Theme.line)
                    switch tab {
                    case "Log": textPane(data["log"].s.isEmpty ? "No log was kept for this step." : data["log"].s)
                    case "Agent": textPane(data["agent"].s.isEmpty ? "Nothing reported." : data["agent"].s)
                    default: diffPane
                    }
                }
            }
        }
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(minWidth: 900, minHeight: 520)
        .navigationTitle(ref.title)
        .onAppear(perform: load)
    }

    func load() {
        let r = ref
        store.fetch({ try AppState.code(r.slug, JSON.parse(r.ref) ?? [:]) }) { data = $0 }
    }

    func open(_ appName: String, _ path: String?) {
        let target = path.map { Files.join(data["repo"].s, $0) } ?? data["repo"].s
        _ = Sh.run(["open", "-a", appName, target], timeout: 20)
    }

    var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("COMMITS").font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted).padding(.bottom, 2)
                if data["commits"].arr.isEmpty { Text("No commits recorded for this step.").font(.callout).foregroundStyle(Theme.muted) }
                ForEach(Array(data["commits"].arr.enumerated()), id: \.offset) { _, c in
                    row(selected: commit == c["short"].s) { commit = commit == c["short"].s ? nil : c["short"].s; file = nil } content: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(c["short"].s).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.accent); Text(c["when"].s).font(.caption2).foregroundStyle(Theme.muted) }
                            Text(c["subject"].s).font(.callout).foregroundStyle(Theme.text).lineLimit(2)
                        }
                    }
                }
                Text("FILES").font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted).padding(.top, 12).padding(.bottom, 2)
                ForEach(Array(data["files"].arr.enumerated()), id: \.offset) { _, f in
                    row(selected: file == f["path"].s) { file = file == f["path"].s ? nil : f["path"].s } content: {
                        HStack {
                            Text((f["path"].s as NSString).lastPathComponent).font(.callout).foregroundStyle(Theme.text).lineLimit(1).help(f["path"].s)
                            Spacer()
                            Text("+\(f["add"].int)").font(.caption.monospacedDigit()).foregroundStyle(Theme.good)
                            Text("−\(f["del"].int)").font(.caption.monospacedDigit()).foregroundStyle(Theme.bad)
                        }
                    }
                }
            }
            .padding(12)
        }
        .background(Theme.rail)
    }

    func row<C: View>(selected: Bool, tap: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        Button(action: tap) {
            content().padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.accent.opacity(0.16) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The diff, narrowed to the chosen commit and/or file.
    var lines: [String] {
        var out: [String] = [], inCommit = commit == nil, inFile = file == nil
        for l in data["diff"].s.components(separatedBy: "\n") {
            if l.hasPrefix("commit ") { inCommit = commit == nil || l.hasPrefix("commit \(commit!)"); inFile = file == nil }
            if l.hasPrefix("diff --git ") { inFile = file == nil || l.hasSuffix(" b/\(file!)") }
            if inCommit && inFile { out.append(l) }
        }
        return out
    }

    var diffPane: some View {
        let ls = lines
        return ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if ls.allSatisfy({ $0.isEmpty }) { Text("No code changes for this step.").foregroundStyle(Theme.muted).padding() }
                let locs = locations(ls)
                ForEach(Array(ls.enumerated()), id: \.offset) { i, l in
                    HStack(spacing: 10) {
                        Text("\(i + 1)").foregroundStyle(Theme.muted.opacity(0.5)).frame(width: 44, alignment: .trailing)
                        Text(l.isEmpty ? " " : l).foregroundStyle(color(l)).fontWeight(l.hasPrefix("commit ") || l.hasPrefix("diff --git") ? .bold : .regular)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)       // one line per diff line, scroll sideways
                            .textSelection(.enabled)
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.vertical, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(bg(l))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if let at = locs[i] { openAt(at.0, at.1) } }
                    .help(locs[i].map { "Double-click to open \($0.0):\($0.1) in VS Code" } ?? "")
                }
            }
            .padding(.vertical, 8)
        }
    }

    /// File and new-file line number of each diff line (nil for headers and removed lines).
    func locations(_ ls: [String]) -> [(String, Int)?] {
        var path = "", n = 0
        return ls.map { l in
            if l.hasPrefix("+++ ") { path = l.hasPrefix("+++ b/") ? String(l.dropFirst(6)) : ""; return nil }
            if l.hasPrefix("@@"), let r = l.range(of: #"\+(\d+)"#, options: .regularExpression) { n = Int(l[r].dropFirst()) ?? 1; return path.isEmpty ? nil : (path, n) }
            if path.isEmpty || l.hasPrefix("diff --git") || l.hasPrefix("commit ") || l.hasPrefix("---") || l.hasPrefix("index ") { if l.hasPrefix("diff --git") || l.hasPrefix("commit ") { path = "" }; return nil }
            if l.hasPrefix("-") { return (path, max(n, 1)) }
            defer { n += 1 }
            return (path, n)
        }
    }

    /// Open a repo file at a line in VS Code (`code --goto`, else the vscode:// URL).
    func openAt(_ path: String, _ line: Int) {
        let full = Files.join(data["repo"].s, path)
        if Sh.which("code") != nil { _ = Sh.run(["code", "--goto", "\(full):\(line)"], timeout: 20) }
        else if let u = URL(string: "vscode://file\(full.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? full):\(line)") { NSWorkspace.shared.open(u) }
    }

    func color(_ l: String) -> Color {
        if l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("diff --git") || l.hasPrefix("index ") { return Theme.muted }
        if l.hasPrefix("+") { return Theme.good }
        if l.hasPrefix("-") { return Theme.bad }
        if l.hasPrefix("@@") || l.hasPrefix("commit ") { return Theme.accent }
        return Theme.text
    }

    func bg(_ l: String) -> Color {
        if l.hasPrefix("+"), !l.hasPrefix("+++") { return Theme.good.opacity(0.08) }
        if l.hasPrefix("-"), !l.hasPrefix("---") { return Theme.bad.opacity(0.08) }
        if l.hasPrefix("commit ") { return Theme.accent.opacity(0.1) }
        return .clear
    }

    func textPane(_ t: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(t).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Phone chat

/// Telegram phone chat: no tunnel, the Mac only polls Telegram. Set up the bot, pair your account, start/stop, pick the model.
struct ChatPage: View {
    @EnvironmentObject var store: Store
    @State private var token = ""
    var body: some View {
        let c = store.state["chat"], bot = c["bot"].s
        VStack(alignment: .leading, spacing: 16) {
            Text("Phone chat").font(.system(size: 26, weight: .medium))
            Text("Chat with the studio from Telegram on your phone. No tunnel: this Mac only makes outgoing requests to Telegram, so nothing here is reachable from the internet. Only your paired Telegram account is answered; release approvals stay on the Mac.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            Card(title: c["configured"].truthy ? "Bot  @\(bot)" : "1 · Create a bot") {
                if !c["configured"].truthy {
                    Text("In Telegram, message @BotFather, send /newbot, choose a name, and copy the token it gives you.").foregroundStyle(Theme.text)
                }
                HStack {
                    SecureField(c["configured"].truthy ? "Replace the bot token" : "Paste the bot token", text: $token).textFieldStyle(.roundedBorder)
                    Button("Save") {
                        let t = token
                        token = ""
                        store.shell([Store.studioBin, "phone", "setup"], "Bot saved; pair it below", input: t + "\n")
                    }
                    .buttonStyle(Pill(primary: !c["configured"].truthy)).disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("The token is kept in your macOS Keychain, never in a file.").font(.caption).foregroundStyle(Theme.muted)
            }

            if c["configured"].truthy {
                Card(title: c["paired"].truthy ? "Paired with \(c["username"].s)" : "2 · Pair your Telegram account") {
                    if c["paired"].truthy {
                        HStack {
                            Text("Only this account is answered.").foregroundStyle(Theme.muted)
                            Spacer()
                            Button("Unpair") { store.shell([Store.studioBin, "phone", "unpair"], "Unpaired") }.buttonStyle(Pill())
                        }
                    } else if !c["pair_code"].s.isEmpty {
                        Text("Open t.me/\(bot) and send:").foregroundStyle(Theme.text)
                        Text("/pair \(c["pair_code"].s)").font(.system(size: 34, weight: .medium, design: .monospaced)).textSelection(.enabled)
                        HStack {
                            Link("Open @\(bot) in Telegram", destination: URL(string: "https://t.me/\(bot)")!).foregroundStyle(Theme.accent)
                            Spacer()
                            Text("Valid 15 minutes. Start the chat below first so the bot can hear you.").font(.caption).foregroundStyle(Theme.muted)
                        }
                    } else {
                        Button("Get a pairing code") { store.shell([Store.studioBin, "phone", "pair"], "Pairing code ready") }.buttonStyle(Pill(primary: true))
                    }
                }

                Card(title: "3 · Run") {
                    HStack(spacing: 10) {
                        Circle().fill(c["running"].truthy ? Theme.good : Theme.muted).frame(width: 10, height: 10)
                        Text(c["running"].truthy ? "Running, also after restarts" : "Stopped").foregroundStyle(Theme.text)
                        Spacer()
                        Text("Answers with").foregroundStyle(Theme.muted)
                        Choice(label: "", value: c["provider"].s, options: ["auto"] + store.state["models"]["providers"].arr.map { $0["name"].s },
                               names: ["auto": "whichever has quota"]) { v in store.shell([Store.studioBin, "phone", "provider", v], "Phone chat answers with \(v)") }
                        Button(c["running"].truthy ? "Stop" : "Start") {
                            store.shell([Store.studioBin, "phone", c["running"].truthy ? "stop" : "start"], c["running"].truthy ? "Phone chat stopped" : "Phone chat started")
                        }
                        .buttonStyle(Pill(primary: !c["running"].truthy))
                    }
                    Text("In Telegram: ask in plain words. /status is instant, /new starts a fresh conversation.").font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

// MARK: - Remote access

/// Remote access for ChatGPT: start/stop the Cloudflare tunnel, copy the connector URL, show sign-in codes, revoke apps.
struct RemotePage: View {
    @EnvironmentObject var store: Store
    @State private var busy = false
    var body: some View {
        let r = store.state["remote"], on = r["running"].truthy, url = r["mcp_url"].s
        VStack(alignment: .leading, spacing: 16) {
            Text("Remote access").font(.system(size: 26, weight: .medium))
            Text("Let ChatGPT (or any chat app that takes a remote MCP connector) run the studio from anywhere: status, queue work, platforms and model settings. Signing in needs a code that only this Mac shows. Whether remote apps may approve releases is set on the Security page.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            ForEach(Array(r["pending"].arr.enumerated()), id: \.offset) { _, p in
                Card {
                    Label("\(p["client"].s) is signing in", systemImage: "person.badge.key").foregroundStyle(Theme.accent)
                    Text(p["code"].s).font(.system(size: 44, weight: .medium, design: .monospaced)).kerning(8).textSelection(.enabled)
                    Text("Type this code on the sign-in page. Don't share it with anyone else; if you didn't start a sign-in, ignore it.")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
            }

            Card(title: "Tunnel", component: "cloudflared") {
                if r["cloudflared"].s.isEmpty {
                    Text("Remote access uses Cloudflare's free tunnel tool, cloudflared, which isn't installed.").foregroundStyle(Theme.muted)
                    Button("Install cloudflared (Homebrew)") { store.shell(["/opt/homebrew/bin/brew", "install", "cloudflared"], "cloudflared installed") }
                        .buttonStyle(Pill(primary: true))
                } else {
                    HStack(spacing: 10) {
                        Circle().fill(on ? Theme.good : Theme.muted).frame(width: 10, height: 10)
                        Text(on ? (url.isEmpty ? "Starting… waiting for the public address" : "On") : "Off").foregroundStyle(Theme.text)
                        Spacer()
                        Button(on ? "Stop" : "Start") {
                            if on { store.shell([Store.studioBin, "remote", "stop"], "Remote access stopped") } else { store.startRemote() }
                        }
                        .buttonStyle(Pill(primary: !on))
                    }
                    if !url.isEmpty {
                        HStack {
                            Text(url).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string); store.message = "Connector URL copied" }
                                label: { Label("Copy", systemImage: "doc.on.doc") }.buttonStyle(Pill())
                        }
                        .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
                        if !r["agent_card_url"].s.isEmpty {
                            Text("Other agents can also connect over A2A (Agent2Agent) with the same sign-in: point them at \(r["agent_card_url"].s)")
                                .font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        if r["tunnel"].s == "quick" {
                            Text("This quick-tunnel address changes each time remote access starts; update the connector in ChatGPT when it does. For a fixed address use a named Cloudflare tunnel: `studio remote start --tunnel NAME --hostname studio.example.com`.")
                                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Card(title: "Connect apps on this Mac") {
                Text("Add the studio's owner tools (game-studio MCP server) to local apps. Configs are backed up first.").foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    ForEach([("VS Code", "vscode"), ("Claude Code", "claude-code"), ("Claude", "claude-desktop"), ("Codex", "codex"), ("Xcode", "xcode")], id: \.1) { name, id in
                        Button(name) { store.shell([Store.studioBin, "connect", id], "\(name) connected") }.buttonStyle(Pill())
                    }
                }
            }

            Card(title: "Connect ChatGPT", component: "mcp_server") {
                ForEach(Array(["Start remote access above and copy the connector URL.",
                               "Open ChatGPT in your browser and click Plugins in the main sidebar (not in Settings).",
                               "Choose + › Add custom MCP server: name it Game Studio, paste the URL, choose OAuth as the authentication.",
                               "ChatGPT opens the studio sign-in page. Enter the code this app shows, then Allow.",
                               "In a chat, turn on the Game Studio plugin and ask, e.g. “what is the studio doing?”"].enumerated()), id: \.offset) { i, t in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(i + 1)").font(.caption.weight(.bold)).frame(width: 20, height: 20).background(Circle().fill(Theme.accent.opacity(0.2))).foregroundStyle(Theme.accent)
                        Text(t).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Card(title: "Connected apps", component: "remote") {
                if r["clients"].arr.isEmpty { Text("None yet.").foregroundStyle(Theme.muted) }
                ForEach(Array(r["clients"].arr.enumerated()), id: \.offset) { _, c in
                    HStack {
                        Image(systemName: c["signed_in"].truthy ? "checkmark.seal.fill" : "seal").foregroundStyle(c["signed_in"].truthy ? Theme.good : Theme.muted)
                        Text(c["name"].s).foregroundStyle(Theme.text)
                        Text(c["last_used"].isNull ? "never used" : "last used " + Date(timeIntervalSince1970: c["last_used"].dbl).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(Theme.muted)
                        Spacer()
                        Button("Revoke") { let id = c["id"].s; store.act { try Remote.revoke(id); return ["ok": true, "message": "Access revoked"] } }.buttonStyle(Pill())
                    }
                }
            }
        }
    }
}

// MARK: - Window

/// VS Code-like three panes in Apple's own containers: a resizable sidebar, the page filling the centre, and Run settings as a
/// resizable inspector (both sides start at the same width; the toolbar toggles each, and the window can go full screen).
struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var page: Page = .home
    @AppStorage("runSettingsShown") private var settings = true
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var scope = Scope()
    @State private var focus: String?
    @AppStorage(Origins.key) private var originsShown = true

    var body: some View {
        let s = store.state
        let app = s["apps"].arr.first { if case .app(let slug) = page { return $0["slug"].s == slug }; return false }
        NavigationSplitView(columnVisibility: $columns) {
            Rail(page: $page)
                .navigationSplitViewColumnWidth(min: 200, ideal: 270, max: 420)
                .sheet(isPresented: $store.newApp) { NewAppSheet { page = .app($0) }.environmentObject(store) }
        } detail: {
            detail(s, app)
                .navigationTitle(app?["name"].s ?? page.title)
                .inspector(isPresented: $settings) {
                    RunSettings(page: $page).inspectorColumnWidth(min: 220, ideal: 270, max: 480)
                }
                .toolbar { toolbar(s) }
        }
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(minWidth: 760, minHeight: 560)
        .onChange(of: s["apps"].arr.count) {          // the selected app was removed: fall back to Home
            if case .app = page, app == nil { page = .home }
        }
        .modifier(UsageFallbackAsk())
        .environment(\.openComponent) { id in focus = id; page = .components }
    }

    func detail(_ s: JSON, _ app: JSON?) -> some View {
        VStack(spacing: 0) {
            if !store.message.isEmpty {
                HStack {
                    Image(systemName: "info.circle").foregroundStyle(Theme.accent)
                    Text(store.message).textSelection(.enabled)
                    Spacer()
                    Button { store.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
                .font(.callout).foregroundStyle(Theme.text)
                .padding(10).glass(RoundedRectangle(cornerRadius: 14, style: .continuous), tint: Theme.accent.opacity(0.25))
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !s["error"].s.isEmpty { Text(s["error"].s).foregroundStyle(Theme.bad) }
                    if store.loaded, page != .components { PageOrigins(page: app == nil ? page.id : "app") }
                    if !store.loaded { ProgressView().frame(maxWidth: .infinity) }
                    else if page == .components { ComponentsPage(focus: $focus) }
                    else if let app { AppPage(app: app) { scope = Scope(app: app["slug"].s); page = .specialists } }
                    else if page == .usage { UsagePage() }
                    else if page == .specialists { SpecialistsPage(scope: $scope) }
                    else if page == .remote { RemotePage() }
                    else if page == .chat { ChatPage() }
                    else if page == .agent { AgentPage() }
                    else if page == .security { SecurityPage() }
                    else if page == .restorePoints { RestorePointsPage() }
                    else if page == .knowledge { KnowledgePage() }
                    else if page == .diagnostics { DiagnosticsPage() }
                    else if page == .guide { GuidePage { page = Page.named($0, firstApp: s["apps"].arr.first?["slug"].s) } }
                    else { HomePage(page: $page) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            if let app {
                Composer(slug: app["slug"].s, oses: app["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s }).id(app["slug"].s)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StudioBackdrop())
    }

    @ToolbarContentBuilder func toolbar(_ s: JSON) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            DeviceLight(signal: store.device) { store.refreshDevice() }
            if case .app(let slug) = page {
                Button { store.runOnDevices(slug) } label: {
                    Label(store.deviceRunning ? "Running…" : "Run on iPhone/iPad", systemImage: store.deviceRunning ? "hourglass" : "iphone.and.arrow.forward")
                }
                .disabled(store.deviceRunning || store.device["state"].s != "ready")
                .help("Builds the current scheme and runs it on every connected iPhone and iPad.")
            }
            if s["paused_all"].truthy { Chip(text: "ALL PAUSED", color: Theme.warn, filled: true) }
            MasterPause(store: store, toolbar: true)
            Button { store.act { ["ok": true, "message": J(try AppState.start())] } } label: { Label("Start studio", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).tint(Theme.prominent)
                .disabled(s["paused_all"].truthy || s["running"].truthy || s["queued"].int == 0)
                .help("Runs queued work now. \(s["queued"].int) item(s) queued.")
            Button {
                store.act {
                    let d = try RunDump.make()
                    DispatchQueue.main.async {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(RunDump.prompt(d), forType: .string)
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: d)])
                    }
                    let problems = RunDump.summary(d).filter { $0.hasPrefix("✗") }.count
                    return ["ok": true, "message": J("Debug bundle exported (its triage found \(problems) problem\(problems == 1 ? "" : "s")); prompt copied")]
                }
            } label: { Label("Debug export", systemImage: "stethoscope") }
                .help("Debug export: a triage, the whole database (secrets redacted), logs, traces and a replay script in one folder for an outside AI agent; shows it in Finder and copies a prompt")
            Toggle(isOn: $originsShown) { Label("Origins", systemImage: "square.stack.3d.up") }
                .help(originsShown ? "Hide where each part comes from (Studio, SwilChain, plugin, outside tool)" : "Show where each part comes from (Studio, SwilChain, plugin, outside tool)")
            Button { settings.toggle() } label: { Label("Run settings", systemImage: "sidebar.trailing") }
                .help(settings ? "Hide Run settings" : "Show Run settings")
        }
    }
}

/// Top-bar light for the connected iPhones/iPads (each named with its own dot; hover lists the reasons): glows green when a signed device run would work, red with the reason when it
/// would fail on signing/provisioning, grey when none is connected. Click to re-check now.
struct DeviceLight: View {
    let signal: JSON
    let recheck: () -> Void
    @State private var pulse = false
    private func dot(_ c: Color, glow: Bool) -> some View {
        Circle().fill(c).frame(width: 9, height: 9).shadow(color: glow ? c.opacity(pulse ? 0.95 : 0.4) : .clear, radius: pulse ? 7 : 3)
    }
    var body: some View {
        let st = signal["state"].s
        let c = st == "ready" ? Theme.good : st == "blocked" ? Theme.bad : Theme.muted
        Button(action: recheck) {
            HStack(spacing: 6) {
                Image(systemName: "iphone").font(.caption)
                let devs = signal["devices"].arr
                if devs.isEmpty {
                    dot(c, glow: st == "ready")
                    Text(signal.isNull || st.isEmpty ? "Checking device…" : signal["title"].s).font(.caption.weight(.medium)).lineLimit(1)
                } else {
                    ForEach(Array(devs.enumerated()), id: \.offset) { _, d in
                        let ok = d["state"].s == "ready"
                        dot(ok ? Theme.good : Theme.bad, glow: ok)
                        Text(d["name"].s).font(.caption.weight(.medium)).lineLimit(1)
                    }
                }
            }
            .foregroundStyle(st == "none" || st.isEmpty ? Theme.muted : Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(c.opacity(0.12)))
            .overlay(Capsule().stroke(c.opacity(st == "ready" ? 0.8 : 0.4)))
        }
        .buttonStyle(.plain)
        .help(signal["detail"].s.isEmpty ? "Checking the connected device…" : signal["detail"].s + " Click to re-check.")
        .onAppear { withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { pulse = true } }
    }
}

/// Popup when the free Keychain usage read failed and the owner's fallback setting is "ask".
struct UsageFallbackAsk: ViewModifier {
    @EnvironmentObject var store: Store
    @State private var answered: Set<String> = []

    func body(content: Content) -> some View {
        let asks = store.state["usage_ask"].obj
        let p = asks.keys.sorted().first { !answered.contains("\($0):\(asks[$0]!["ts"].dbl)") }
        let a = p.map { asks[$0]! } ?? .null
        let name = p == "claude" ? "Claude" : "ChatGPT (Codex)"
        return content.alert("\(name) usage couldn't be read from the Keychain", isPresented: Binding(get: { p != nil }, set: { _ in })) {
            if let p {
                let answer = { (c: String) in
                    answered.insert("\(p):\(a["ts"].dbl)")
                    store.act { try Quota.answerFallback(p, c) }
                }
                Button("Fall back this time") { answer("once") }
                Button("Always fall back") { answer("always") }
                Button("Never fall back") { answer("never") }
                Button("Not now", role: .cancel) { answer("later") }
            }
        } message: {
            Text("\(a["why"].s)\n\nFall back to \(a["fallback"].s)? You can change this later on the Usage page.")
        }
    }
}

/// Master switch: stops new work, halts running work at its next step and stops background usage probes. ⇧⌘P.
struct MasterPause: View {
    @ObservedObject var store: Store
    var toolbar = false
    var body: some View {
        let paused = store.state["paused_all"].truthy
        Button {
            store.act { AppState.change(paused ? "Resumed" : "Everything is paused") { try Projects.pauseAll(!paused) } }
        } label: {
            Label(paused ? "Resume everything" : "Pause everything", systemImage: paused ? "play.circle.fill" : "pause.circle.fill")
        }
        .modifier(PauseStyle(toolbar: toolbar, paused: paused))
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .help(paused ? "Resume all studio work" : "Stop new work, halt running work after its current step, stop usage probes")
    }
}

private struct PauseStyle: ViewModifier {
    let toolbar: Bool, paused: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if toolbar { content.labelStyle(.titleAndIcon).foregroundStyle(paused ? Theme.warn : Theme.text) } else { content.buttonStyle(Pill(primary: paused)) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opens the main window; set by the always-alive menu bar item, since SwiftUI's openWindow is only reachable from a view.
    static var openMain: (() -> Void)?

    /// `studio ui` / Dock click while running with the window closed: bring the window back instead of doing nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppDelegate.openMain?() }
        return true
    }

    /// The opt-in live capture route (STUDIO_CAPTURE_LIVE or capture.live_port), kept open while the app runs.
    static var captureLive: HTTPListener?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)                  // also when run as a bare binary, outside the .app bundle
        NSApp.activate(ignoringOtherApps: true)
        if let port = CaptureLive.requestedPort() {
            do { AppDelegate.captureLive = try CaptureLive.start(port: port).listener }
            catch { NSLog("live capture route not started: \(error)") }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }   // stays in the menu bar
}

@main
struct StudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Game Studio", id: "main") {
            ContentView().environmentObject(store)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        WindowGroup("Platform", id: "platform", for: PlatformRef.self) { $ref in     // one window per app + OS
            if let ref { PlatformWindow(ref: ref).environmentObject(store) }
        }
        .defaultSize(width: 980, height: 560)
        WindowGroup("Code", id: "code", for: CodeRef.self) { $ref in              // the code behind one chart step
            if let ref { CodeWindow(ref: ref).environmentObject(store) }
        }
        .defaultSize(width: 1100, height: 700)
        WindowGroup("Terminal", id: "terminal", for: Int.self) { $id in           // one terminal per work item
            if let id { WorkTerminalWindow(id: id).environmentObject(store) }
        }
        .defaultSize(width: 900, height: 560)
        MenuBarExtra {
            Text(store.state["status"].s)
            if !store.decisions.isEmpty { Text("\(store.decisions.count) item(s) need your decision") }
            Divider()
            Button("Open Game Studio") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            MasterPause(store: store)
            Button("Start studio") { store.act { ["ok": true, "message": J(try AppState.start())] } }
                .disabled(store.state["paused_all"].truthy || store.state["running"].truthy || store.state["queued"].int == 0)
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: store.state["paused_all"].truthy ? "pause.circle.fill" : store.decisions.isEmpty ? "hammer" : "exclamationmark.bubble.fill")
                .onAppear { AppDelegate.openMain = { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) } }
            if !store.decisions.isEmpty { Text("\(store.decisions.count)") }
        }
    }
}

func fmtTokens(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1fk", Double(n) / 1e3) : "\(n)" }

/// The studio agent: ask anything about the studio or have it act. It uses only the studio's owner tools (no shell or files),
/// so it can do exactly what the studio can; release approvals stay on their decision cards. Runs as `studio agent ask`.
struct AgentPage: View {
    @EnvironmentObject var store: Store
    @State private var info: JSON = [:]
    @SceneStorage("studioAgentDraft") private var draft = ""
    @State private var pending = ""
    @State private var error = ""
    @State private var confirmNewConversation = false
    @State private var requestToken: Sh.CancellationToken?
    @State private var transcriptAtBottom = true
    @State private var showAbout = false
    @State private var lastQuestion = ""
    static let can = ["Explain the studio and its live state: apps, work, phases, models, usage, quotas",
                      "Queue, pause, resume, retry or cancel work; start or pause the studio",
                      "Change models, the token profile, specialists, platforms and quota reserves",
                      "Create restore points and sync apps; every action is audited"]
    static let cannot = ["No shell, files or web: only the studio's own tools",
                         "Cannot approve releases, signing, uploads or submissions (use their cards)"]
    static let examples = ["What needs me?", "What is each app doing?", "How much usage is left?", "Which models are in use?", "What failed recently?"]
    var body: some View {
        let empty = info["history"].arr.isEmpty && pending.isEmpty && error.isEmpty
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles").font(.system(size: 18)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Circle().fill(Theme.accent))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Studio agent").font(.title2.weight(.semibold))
                    Text("Acts only through the studio's own tools. Claude or Codex is just its engine.")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { showAbout.toggle() } label: { Label("What it can do", systemImage: "info.circle") }.buttonStyle(Pill())
                    .popover(isPresented: $showAbout, arrowEdge: .bottom) { abilities.padding(16).frame(width: 440) }
                Button {
                    if info["history"].arr.isEmpty { resetConversation() } else { confirmNewConversation = true }
                } label: { Label("New conversation", systemImage: "square.and.pencil") }
                    .buttonStyle(Pill()).disabled(!pending.isEmpty || empty)
                    .confirmationDialog("Start a new conversation?", isPresented: $confirmNewConversation, titleVisibility: .visible) {
                        Button("Start new conversation", role: .destructive) { resetConversation() }
                        Button("Cancel", role: .cancel) { }
                    } message: { Text("The current conversation is cleared.") }
            }
            Card(component: "studio_agent") {
                // The transcript takes the window's free height, so the message box stays in view like a chat.
                Group { if empty { emptyState } else { transcript } }
                    .containerRelativeFrame(.vertical) { height, _ in max(240, height - 250) }
                Divider().overlay(Theme.line)
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask the studio agent…", text: $draft, axis: .vertical).lineLimit(1...6).textFieldStyle(.plain)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                        .onSubmit(send).disabled(!pending.isEmpty)
                        .onKeyPress(keys: [.return], phases: .down) { press in      // Return sends (onSubmit); Shift+Return adds a line
                            guard press.modifiers.contains(.shift) else { return .ignored }
                            draft += "\n"
                            return .handled
                        }
                        .accessibilityLabel("Message for Studio agent")
                    if pending.isEmpty {
                        Button(action: send) { Label("Send", systemImage: "arrow.up") }.buttonStyle(Pill(primary: true))
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button(action: stop) { Label("Stop", systemImage: "stop.fill") }.buttonStyle(Pill()).accessibilityLabel("Stop agent request")
                    }
                }
                HStack(spacing: 8) {
                    Picker("Engine", selection: Binding(get: { info["provider"].str ?? "auto" }, set: { p in
                        info["provider"] = J(p)
                        store.shell([Store.studioBin, "agent", "provider", p], "Studio agent answers with \(p)")
                    })) {
                        Text("Automatic").tag("auto")
                        if needsModelID(info["provider"].str ?? "") {
                            Text("Select a model ID…").tag(info["provider"].s)
                        }
                        ForEach(store.state["models"]["providers"].arr, id: \.description) { provider in
                            let name = provider["name"].s
                            let models = ModelVersions.ordered(provider["models"].strings)
                            Section(name == "codex" ? "ChatGPT / Codex" : name.capitalized) {
                                ForEach(models, id: \.self) { model in
                                    Text(name == "claude" && ["haiku", "sonnet", "opus"].contains(model) ? "\(model) (latest alias)" : model)
                                        .tag("\(name):\(model)")
                                }
                            }
                        }
                    }.frame(width: 300).controlSize(.small)
                        .help("Choose the model ID passed directly to Claude or Codex.")
                    Picker("Effort", selection: Binding(get: { info["effort"].str ?? "" }, set: { e in
                        info["effort"] = J(e)
                        store.shell([Store.studioBin, "agent", "effort", e.isEmpty ? "default" : e], "Studio agent effort set")
                    })) {
                        Text("Default").tag("")
                        ForEach(agentEfforts, id: \.self) { Text($0.capitalized).tag($0) }
                    }.frame(width: 130).controlSize(.small).help("Choose the provider's reasoning effort.")
                    Toggle("Work directly", isOn: Binding(get: { info["direct"].truthy }, set: { on in
                        info["direct"] = .bool(on)
                        store.shell([Store.studioBin, "agent", "direct", on ? "on" : "off"], on ? "Studio agent works directly" : "Studio agent queues work items")
                    })).toggleStyle(.switch).controlSize(.small)
                        .help("On: the agent does the work itself in an app's repository with the studio's file, terminal and web tools. Off: it creates work items for specialists.")
                    Text(engineDescription(info["provider"].str ?? "auto")).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                    Spacer()
                    Text("Return sends · Shift+Return adds a line").font(.caption2).foregroundStyle(Theme.muted)
                }
            }
        }
        .onAppear(perform: load)
    }

    var abilities: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.can, id: \.self) { t in Label(t, systemImage: "checkmark.circle").foregroundStyle(Theme.good) }
            if info["direct"].truthy {
                Label("Work directly is on: edits files, runs commands and searches the web inside an app's repository", systemImage: "checkmark.circle").foregroundStyle(Theme.good)
            }
            ForEach(info["direct"].truthy ? Array(Self.cannot.dropFirst()) : Self.cannot, id: \.self) { t in Label(t, systemImage: "xmark.circle").foregroundStyle(Theme.muted) }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    var emptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image(systemName: "sparkles").font(.system(size: 30)).foregroundStyle(Theme.accent)
            Text("What can I help with?").font(.title3.weight(.semibold))
            Text("Ask about live studio state, or have it queue work, change models, or create restore points.")
                .foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            VStack(spacing: 8) {
                HStack(spacing: 8) { ForEach(Self.examples.prefix(3), id: \.self) { example($0) } }
                HStack(spacing: 8) { ForEach(Self.examples.dropFirst(3), id: \.self) { example($0) } }
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity)
    }

    var transcript: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(info["history"].arr.enumerated()), id: \.offset) { index, h in
                            if h["role"].s == "tool" { toolRow(h["text"].s).id(index) }
                            else { bubble(h["role"].s == "owner", h["text"].s, h["provider"].s).id(index) }
                        }
                        if !pending.isEmpty {
                            bubble(true, pending, "")
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(Theme.muted) }.id("tail")
                        }
                        if !error.isEmpty {
                            HStack {
                                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.bad).textSelection(.enabled)
                                Spacer()
                                Button("Retry") { draft = lastQuestion; send() }.disabled(lastQuestion.isEmpty).accessibilityLabel("Retry failed request")
                            }.id("tail")
                        }
                    }
                    .padding(.trailing, 10)
                    .background(GeometryReader { content in Color.clear.preference(key: TranscriptBottomKey.self, value: content.frame(in: .named("transcript")).maxY) })
                }.coordinateSpace(name: "transcript")
                .onPreferenceChange(TranscriptBottomKey.self) { bottom in transcriptAtBottom = bottom <= viewport.size.height + 24 }
            }
            .onAppear { if let last = info["history"].arr.indices.last { proxy.scrollTo(last, anchor: .bottom) } }
            .onChange(of: info["history"].arr.count) { _, _ in
                if transcriptAtBottom, let last = info["history"].arr.indices.last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .onChange(of: pending) { _, now in if !now.isEmpty { withAnimation { proxy.scrollTo("tail", anchor: .bottom) } } }
            .onChange(of: error) { _, now in if !now.isEmpty { withAnimation { proxy.scrollTo("tail", anchor: .bottom) } } }
        }
    }

    func bubble(_ mine: Bool, _ text: String, _ provider: String) -> some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            Group { if mine { Text(text) } else { MarkdownText(text: text) } }
                .textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 14).fill(mine ? Theme.accent.opacity(0.18) : Theme.raised))
                .frame(maxWidth: 640, alignment: mine ? .trailing : .leading)
            HStack(spacing: 6) {
                if !mine { Label(provider.isEmpty ? "Studio agent" : "Studio agent · \(provider) engine", systemImage: "sparkles") }
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy message").accessibilityLabel("Copy message")
            }.font(.caption2).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    func example(_ text: String) -> some View { Button(text) { draft = text; send() }.buttonStyle(Pill()).accessibilityLabel("Send example prompt: \(text)") }
    func toolRow(_ text: String) -> some View { DisclosureGroup { Text(text).font(.caption).textSelection(.enabled) } label: { Label(text.isEmpty ? "Studio tool" : text, systemImage: "wrench.and.screwdriver").lineLimit(1) }.font(.caption).foregroundStyle(Theme.muted) }
    func stop() { requestToken?.cancel(); requestToken = nil; pending = "" }

    func load() { store.fetch({ StudioAgent.status() }) { info = $0 } }
    func resetConversation() { store.fetch({ StudioAgent.reset(); return StudioAgent.status() }) { info = $0 }; error = "" }

    func needsModelID(_ engine: String) -> Bool {
        let (_, model) = StudioAgent.split(engine)
        return engine != "auto" && model == nil
    }

    func engineDescription(_ engine: String) -> String {
        if engine == "auto" { return "Automatic: Studio chooses the provider; its standard model may change." }
        let (provider, selected) = StudioAgent.split(engine)
        let info = store.state["models"]["providers"].arr.first { $0["name"].s == provider }
        let model = selected ?? info?["tiers"]["standard"].s ?? ""
        if provider == "claude" && ["haiku", "sonnet", "opus"].contains(model) {
            return "Pinned latest-model alias: \(model). Choose a full model ID to pin an exact version."
        }
        return selected == nil ? "\(provider) currently uses its standard model, \(model)." : "Pinned model ID: \(model)."
    }

    var agentEfforts: [String] {
        let provider = StudioAgent.split(info["provider"].str ?? "auto").0
        return store.state["models"]["providers"].arr.first { provider == "auto" || $0["name"].s == provider }?["efforts"].strings ?? []
    }

    /// Long runs go to a separate `studio` process so the app's database worker never waits on a model.
    func send() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, pending.isEmpty else { return }
        draft = ""; error = ""; pending = q; lastQuestion = q
        let token = Sh.CancellationToken(); requestToken = token
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Sh.run([Store.studioBin, "agent", "ask", q], timeout: 960, cancellation: token)
            let why = r.text.components(separatedBy: "\n").first { $0.hasPrefix("FAIL") } ?? String(r.text.suffix(300))
            DispatchQueue.main.async {
                guard requestToken === token else { return }
                requestToken = nil
                pending = ""
                if r.code != 0 { error = "Could not answer: \(why)" }
                load(); store.refresh()
            }
        }
    }
}

private struct TranscriptBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct MarkdownText: View {
    let text: String
    var body: some View {
        // Inline markdown only, keeping line breaks: the full parser folds a multi-line answer into one paragraph.
        if let value = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { Text(value) }
        else { Text(text) }
    }
}
