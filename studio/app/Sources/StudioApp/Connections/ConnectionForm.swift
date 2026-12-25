// Adding or changing what the page cannot know by itself: an app that is not listed, a tool server, another agent command line.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// What the form is for. kind: client (an app), server (tools) or agent.
struct ConnectionEdit: Identifiable {
    let kind: String
    var existing: JSON?
    var id: String { kind + ":" + (existing?["id"].s ?? "") }
}

struct ConnectionForm: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let edit: ConnectionEdit
    @State private var name = ""
    @State private var path = ""
    @State private var key = "mcpServers"
    @State private var match = ""
    @State private var target = ""
    @State private var adapter = "claude"
    @State private var cheap = ""
    @State private var standard = ""
    @State private var deep = ""
    @State private var failed = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(edit.existing.map { "Configure \($0["name"].s)" } ?? ["server": "Add a tool server", "agent": "Add an agent"][edit.kind] ?? "Add an app").font(.title2.weight(.semibold))
            switch edit.kind {
            case "server": server
            case "agent": agent
            default: app
            }
            if !failed.isEmpty { Text(failed).font(.callout).foregroundStyle(Theme.bad).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.existing == nil ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction).disabled(busy || !ready)
            }
        }
        .padding(20).frame(width: 520)
        .onAppear {
            guard let e = edit.existing else { return }
            name = e["name"].s; path = e["path"].s; key = e["key"].s; match = e["match"].s; target = e["target"].s
            if let t = Connections.template(e["id"].s), path.isEmpty { path = t.path; key = t.key; match = t.match }
        }
    }

    private var ready: Bool {
        switch edit.kind {
        case "server": return !name.isEmpty && !target.isEmpty
        case "agent": return ![name, path, cheap, standard, deep].contains("")
        default: return !name.isEmpty && !path.isEmpty
        }
    }

    @ViewBuilder private var app: some View {
        about("The studio adds one entry, game-studio, to the app's own list of tool servers and keeps a copy of the file. The app then starts the studio's tools when it needs them.")
        field("Name", "Cursor", $name)
        file("Its MCP config file", "~/.myapp/mcp.json", $path)
        field("Where the file lists servers", "mcpServers, servers, a.b for nested names, or toml", $key)
        field("The name it reports when it connects", "cursor (| between several)", $match)
        if let e = edit.existing, let t = Connections.template(e["id"].s), (t.path, t.key, t.match) != (path, key, match) {
            Button("Back to what the studio knows about \(t.name)") { path = t.path; key = t.key; match = t.match }.buttonStyle(.borderless)
        }
    }
    @ViewBuilder private var server: some View {
        Label("Agents call its tools without asking you, so add only a server you trust.", systemImage: "exclamationmark.shield").font(.callout).foregroundStyle(Theme.warn)
        field("Name", "Sentry", $name)
        field("Command or address", "npx -y @scope/server, or https://example.com/mcp", $target)
        about("A command is started for each run. Put a part with spaces in quotes.")
    }
    @ViewBuilder private var agent: some View {
        about("A second installation or a compatible command line, for instance with another account. The studio gives it its tools and work like the agents it knows.")
        field("Short name, in small letters", "work-claude", $name)
        Picker("It works like", selection: $adapter) { Text("Claude Code").tag("claude"); Text("Codex").tag("codex"); Text("Gemini CLI").tag("gemini") }.pickerStyle(.segmented)
        file("Its program", "/usr/local/bin/claude-work", $path)
        HStack(spacing: 10) { field("Model for small steps", "haiku", $cheap); field("For normal work", "sonnet", $standard); field("For hard work", "opus", $deep) }
    }

    private func about(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
    private func field(_ label: String, _ example: String, _ v: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Theme.muted)
            TextField("", text: v, prompt: Text(verbatim: example)).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(label)
        }
    }
    private func file(_ label: String, _ example: String, _ v: Binding<String>) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            field(label, example, v)
            Button("Choose…") {
                let p = NSOpenPanel()
                p.showsHiddenFiles = true; p.canChooseDirectories = false
                if p.runModal() == .OK, let u = p.url { v.wrappedValue = u.path }
            }
        }
    }

    private func save() {
        guard ready, !busy else { return }
        busy = true; failed = ""
        let e = edit, n = name, p = path, k = key, m = match, t = target, a = adapter, models = [cheap, standard, deep]
        store.act({
            var r = ""
            switch (e.kind, e.existing?["id"].s) {
            case ("agent", _): _ = try Models.addProvider(n, adapter: a, bin: p, models: models); r = "OK \(n) added. Switch it on when it should get work"
            case ("server", let id?): r = Connections.update(id, ["name": n, "target": t])
            case ("server", nil): r = Connections.addServer(name: n, target: t)
            case (_, let id?): r = Connections.update(id, ["name": n, "path": p, "key": k, "match": m])
            default: r = Connections.addClient(name: n, path: p, key: k, match: m)
            }
            guard !r.hasPrefix("FAIL") else { throw StudioError.value(String(r.dropFirst(5))) }
            return ["ok": true, "message": J(r.hasPrefix("OK ") ? String(r.dropFirst(3)) : r)]
        }) { r in
            busy = false
            guard r["ok"].truthy else { failed = r["message"].s; return }
            dismiss()
            let id = e.existing?["id"].s ?? Connections.slug(n)
            if e.kind == "agent" { store.lookAtAgents(after: 0) } else if Connections.isActive(id) { store.check("app:\(id)") }
        }
    }
}
