// Add, edit and check connections.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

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
