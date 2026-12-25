// Connections: the agents the studio runs, the apps that use it and the tools that its agents get. Each row proves that it works or says what to do.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

struct ConnectionsPage: View {
    @EnvironmentObject var store: Store
    @State private var form: ConnectionEdit?
    @State private var deleting: JSON?
    private let clock = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        let b = store.state["connections"], rows = b["rows"].arr, agents = b["agents"].arr, use = b["use"], wrong = b["attention"].arr
        let apps = rows.filter { $0["kind"].s != "server" }, tools = rows.filter { $0["kind"].s == "server" }
        let mine = apps.filter { $0["active"].truthy || !$0["trouble"].isNull || $0["kind"].s == "remote" }
        VStack(alignment: .leading, spacing: 24) {
            header
            if !wrong.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(wrong.count == 1 ? "One thing needs you" : "\(wrong.count) things need you").font(.headline).foregroundStyle(Theme.text)
                    LinkTroubles(wrong: wrong)
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.warn.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.warn.opacity(0.5)))
            }
            ConnectionsMap(apps: mine.filter { $0["active"].truthy }, agents: agents.filter { $0["active"].truthy }, tools: tools.filter { $0["active"].truthy }, use: use)
            part("Agents the studio runs", "Their own command lines do the work, on the plan you are signed in to or on an API key.") {
                let on = agents.filter { $0["active"].truthy }.count
                ForEach(agents, id: \.["id"].s) { AgentRow(a: $0, only: on == 1 && $0["active"].truthy) }
            }
            part("Apps that use the studio", "They start its tool server and can ask for work, status and answers. Releases stay with you on this Mac.") {
                ForEach(mine, id: \.["id"].s) { row($0, use) }
                NearbyApps(apps: apps.filter { !$0["active"].truthy && $0["trouble"].isNull && $0["kind"].s == "client" }, offers: b["offers"].arr, edit: { form = ConnectionEdit(kind: "client", existing: $0) }) { deleting = $0 }
                strangers
            }
            part("Tools your agents get", "Servers whose tools every agent run can call.") { ForEach(tools, id: \.["id"].s) { row($0, use) } }
            ConnectionPromises()
        }
        .onAppear { store.lookAtAgents() }
        .onReceive(clock) { _ in store.lookAtAgents() }
        .sheet(item: $form) { ConnectionForm(edit: $0) }
        .sheet(item: $store.providerSetup) { plan in
            ProviderSetup(plan: plan) {
                store.providerSetup = nil
                store.act({ AppState.change("\(Connections.title(plan.provider).name) is ready") { try Models.onboard(plan.provider) } }) { _ in store.lookAtAgents(after: 0) }
            }
        }
        .sheet(isPresented: $store.vscodeSheet) { VSCodeExtensionSheet() }
        .modifier(DeleteConnection(connection: $deleting))
    }

    private var header: some View {
        let busy = store.busy.contains("check-")
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Connections").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
                Text("The agents the studio runs, the apps that use it and the tools between them.").foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if busy { ProgressView().controlSize(.small).padding(.top, 6) }
            Button { store.check() } label: { Label(busy ? "Checking…" : "Check all", systemImage: "checkmark.shield") }.buttonStyle(Pill()).disabled(busy)
                .help("Starts every connection in use the way the app or the agent would, and counts its tools")
            Menu {
                Button("A tool server for the agents…") { form = ConnectionEdit(kind: "server") }
                Button("An app that is not listed…") { form = ConnectionEdit(kind: "client") }
                Button("Another agent command line…") { form = ConnectionEdit(kind: "agent") }
                let gone = Providers.catalog.filter { !Providers.allNames().contains($0) }
                if !gone.isEmpty {
                    Divider()
                    ForEach(gone, id: \.self) { p in Button("Bring back \(Connections.title(p).name)") { store.act { AppState.change("\(Connections.title(p).name) is back") { try Config.set("providers.\(p).deleted", false) } } } }
                }
            } label: { Label("Add", systemImage: "plus") }.menuStyle(.button).buttonStyle(Pill(primary: true)).fixedSize()
        }
    }

    private func part<C: View>(_ title: String, _ about: String, @ViewBuilder _ rows: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(Theme.text)
            Text(about).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.bottom, 2)
            rows()
        }
    }
    private func row(_ r: JSON, _ use: JSON) -> some View {
        ConnectionRow(r: r, use: use[r["id"].s], edit: { form = ConnectionEdit(kind: r["kind"].s, existing: r) }) { deleting = r }
    }

    /// Something is connected that no row expects: an app that renamed itself, or one that is not listed.
    @ViewBuilder private var strangers: some View {
        let names = store.state["unknown_clients"].strings
        if !names.isEmpty {
            Label("Connected now, but no row expects it: \(names.joined(separator: ", ")). If an app has changed the name it reports, open its row and choose Configure.", systemImage: "questionmark.circle")
                .font(.callout).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Apps on this Mac that could use the studio, each one click away, and those the studio also knows.
private struct NearbyApps: View {
    @EnvironmentObject var store: Store
    let apps: [JSON], offers: [JSON]
    let edit: (JSON) -> Void, delete: (JSON) -> Void
    var body: some View {
        let near = apps.filter { $0["found"].truthy } + offers.filter { $0["found"].truthy }, far = (apps + offers).filter { !$0["found"].truthy }.map { $0["name"].s }.sorted()
        if !near.isEmpty {
            Text("On this Mac and not connected").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).padding(.top, 6)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], spacing: 8) { ForEach(near, id: \.["id"].s, content: card) }
        }
        if !far.isEmpty {
            Text("Also known, and not on this Mac: \(far.joined(separator: ", ")).").font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        }
    }
    private func card(_ r: JSON) -> some View {
        let id = r["id"].s, busy = store.busy.contains("check-app:\(id)")
        return HStack(spacing: 10) {
            LinkIcon(r: r)
            VStack(alignment: .leading, spacing: 1) {
                Text(r["name"].s).font(.callout.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(r["maker"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            if busy { ProgressView().controlSize(.small) }
            else { Button("Connect") { Links.set(store, r, true) }.buttonStyle(Pill()).help("Adds the studio to \(r["name"].s)'s own list of tool servers, and tries it. A copy of the file is kept.") }
        }
        .padding(.horizontal, 12).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
        .contextMenu {
            if r["kind"].s == "client" { Button("Configure…") { edit(r) }; Button("Remove from this list…", role: .destructive) { delete(r) } }
        }
    }
}

/// What the studio does with accounts and with other apps' files, for whoever has to answer for it.
private struct ConnectionPromises: View {
    private static let facts = [
        ("key", "An API key is checked with its provider and then kept in the macOS Keychain. Only the runs of that agent get it. It is in no settings file, log or debug export of the studio."),
        ("creditcard", "An agent whose key is missing, or whose monthly limit is used up, takes no more work. It does not go back to your plan on its own."),
        ("person.badge.shield.checkmark", "On a plan, the agent's own command line holds the sign-in, and the studio starts it unchanged. How much of the plan is used is read with that sign-in too, if macOS has your permission."),
        ("doc.badge.gearshape", "In another app's config file the studio changes its own entry and nothing else, and keeps a copy of the file as it was."),
    ]
    var body: some View {
        Card(title: "What the studio does with your accounts and files") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(Self.facts, id: \.0) { icon, text in
                    GridRow(alignment: .firstTextBaseline) {
                        Image(systemName: icon).foregroundStyle(Theme.accent)
                        Text(text).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
