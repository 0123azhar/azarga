// Create an app or adopt an existing repository.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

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
    @State private var prefix = Projects.bundlePrefix ?? ""
    @State private var repo = ""
    @State private var base = "HEAD"
    @State private var check: JSON = [:]
    @State private var checking = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add app").font(.title2.weight(.semibold))
            Picker("What to add", selection: $mode) {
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
        .onAppear { if store.state["setup"]["items"].arr.contains(where: { $0["id"].s == "gh" && !$0["ok"].truthy }) { github = "none" } }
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
            if simulatorMissing {
                Text("This Mac has no iOS Simulator yet, so the studio can only compile this app, not test it. The Setup checklist on Home has the command that gets it.")
                    .font(.caption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
            if !plats.isEmpty { identifierFields }
            Picker("Repository", selection: $github) {
                Text("New private GitHub repo").tag("private"); Text("New public GitHub repo").tag("public"); Text("Local only").tag("none")
            }
            let slug = Projects.slugify(name)
            Text(slug.isEmpty ? " " : "Creates \(Files.join(Config.get("products_dir").s, slug))" + (github == "none" ? "" : " and github.com/<you>/\(slug) (via gh)"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private var simulatorMissing: Bool {
        !plats.isDisjoint(with: ["ios", "ipados"]) && store.state["setup"]["items"].arr.contains { $0["id"].s == "ios-simulator" && !$0["ok"].truthy }
    }

    /// Apple knows an app by its identifier for good, so its owner decides on it here and not after the first upload.
    private var identifierFields: some View {
        let own = prefix.trimmed, slug = Projects.slugify(name), id = Projects.defaultBundle(slug.isEmpty ? "app" : slug, prefix: own.isEmpty ? nil : own)
        return Group {
            TextField("Identifier prefix, for example com.yourname", text: $prefix).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            Text(own.isEmpty ? "Without your own prefix the app is called \(id), a placeholder that Apple may refuse. You can set yours later with `studio bundle`, but not after the first upload."
                 : validPrefix ? "Apple will know the app as \(id). This cannot change after the first upload. The prefix is kept for your next apps."
                 : "Use letters, digits, hyphens and periods, like com.yourname.")
                .font(.caption).foregroundStyle(own.isEmpty || !validPrefix ? Theme.warn : .secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var validPrefix: Bool { prefix.trimmed.isEmpty || Projects.isBundle(prefix.trimmed) }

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
            let n = name, k = kind, pl = Projects.apple.filter { plats.contains($0) }, g = github == "none" ? nil : github, own = prefix.trimmed
            let slug = Projects.slugify(n), id = Projects.defaultBundle(slug, prefix: own.isEmpty ? nil : own)      // as `identifierFields` shows it
            store.fetch({
                if !own.isEmpty, own != Projects.bundlePrefix { try Projects.setBundlePrefix(own) }
                return try Projects.new(n, kind: k, platforms: pl, bundleId: id, github: g)
            }) { r in
                busy = false
                if let e = r["error"].str {
                    error = e
                    if (try? DB.project(slug)) != nil { store.say(e, failed: true); store.refresh(); opened(slug); dismiss() }
                } else { store.say("Created \(r["name"].s)"); store.refresh(); opened(r["slug"].s); dismiss() }
            }
        }
        .keyboardShortcut(.defaultAction).disabled(Projects.slugify(name).isEmpty || plats.isEmpty || !validPrefix || busy)
    }

    private var adoptButton: some View {
        Button(busy ? "Adding…" : "Add to Studio") {
            busy = true; error = ""
            let r = repo, n = name, k = kind, pl = Projects.apple.filter { plats.contains($0) }, b = base
            store.fetch({ try Projects.adopt(r, n, kind: k, platforms: pl, base: b) }) { result in
                busy = false
                if let e = result["error"].str { error = e; runCheck() }
                else { store.say("Added \(result["name"].s)"); store.refresh(); opened(result["slug"].s); dismiss() }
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
            if selectSuggestedBase, !result["platforms"].strings.isEmpty { plats = Set(result["platforms"].strings) }
        }
    }
}
