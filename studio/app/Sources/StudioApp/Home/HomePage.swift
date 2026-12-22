// Home: what needs the owner, the work under way and the suggested next task.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

struct DecisionsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let waits = store.state["waits"].arr
        if store.decisions.isEmpty && waits.isEmpty {
            let known = store.known
            Card {
                Label(known ? "Nothing needs you right now." : Store.unknown, systemImage: known ? "checkmark.circle" : "questionmark.circle")
                    .foregroundStyle(Theme.muted)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(store.decisions.enumerated()), id: \.offset) { _, d in
                    Card {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
                            Text(d["text"].s).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        let id = d["work"].int, key = "decide-\(id)"
                        let choices = ForEach(Array(d["options"].strings.enumerated()), id: \.offset) { i, opt in
                            Button { store.act(key: key) { try AppState.act(id, opt) } } label: { Text(opt).multilineTextAlignment(.leading) }
                                .buttonStyle(Pill(primary: i == 0))
                        }
                        ViewThatFits(in: .horizontal) {              // beside each other only when every choice can be read
                            HStack { choices }.fixedSize()
                            VStack(alignment: .leading) { choices }
                        }
                        .disabled(store.busy.contains(key))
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
                Picker("Kind of work", selection: $kind) { ForEach(["product", "feature", "fix", "qa", "release"], id: \.self) { Text($0) } }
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
            section(store.decisions.isEmpty ? "Decisions" : "Needs your decision (\(store.decisions.count))") { DecisionsView() }
            section("Connections") {
                let links = store.state["links"].arr, running = store.state["running"].truthy
                let apps = links.filter { !MCPHub.isServer($0) }, servers = links.filter(MCPHub.isServer)
                HStack(spacing: 12) {
                    Text("\(apps.filter { $0["active"].truthy }.count) of \(apps.count) apps connected · \(apps.filter { $0["state"].s == "on" }.count) live now · \(servers.filter { $0["active"].truthy }.count) servers in use")
                        .font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    Spacer()
                    Picker("Connections as", selection: $connView) { Text("Overview").tag("overview"); Text("Flow").tag("flow") }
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
            section("Apps") {
                HStack {
                    if apps.isEmpty { Text(store.known ? "No apps yet. Create one or add an existing repository." : Store.unknown).foregroundStyle(Theme.muted) }
                    Spacer()
                    Button { store.newApp = true } label: { Label("Add app", systemImage: "plus") }.buttonStyle(Pill(primary: true))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                    ForEach(Array(apps.enumerated()), id: \.offset) { _, a in
                        Button { page = .app(a["slug"].s) } label: {
                            Card(title: a["name"].s) {
                                HStack {
                                    Chip(text: a["kind"].s)
                                    if a["state"].s != "active" { Chip(text: a["state"].s, color: Theme.warn) }
                                    if !a["trouble"].isNull { Chip(text: "folder not available", color: Theme.warn) }
                                }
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
