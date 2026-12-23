// The hub on Home: what the studio is connected to, and each connection's menu.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// How the studio is wired, read left to right like a workflow:
/// ① apps you chat in (their own AI) start the studio's owner MCP server → ② the studio queues work and its scheduler
/// → ③ runs Claude / Codex CLIs per work step (models by tier) → ④ the MCP tools those agents (and the studio) use.
/// Card colour = state (green live, amber configured/ready, grey off). ⇄ marks one product on both ends (e.g. Xcode).
struct MCPHub: View {
    @EnvironmentObject var store: Store
    let links: [JSON], running: Bool
    @State private var editing: JSON?
    @State private var deleting: JSON?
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
                column("③ Studio agents", "Headless CLIs on your subscriptions; tier → model is set in Run settings.") {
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
        .modifier(DeleteConnection(connection: $deleting))
    }

    func card(_ l: JSON, ai: String, how: String) -> some View {
        let both = !l["pair"].s.isEmpty && links.contains { $0["id"].s == l["pair"].s }
        return FlowCard(icon: Self.isServer(l) ? "server.rack" : l["kind"].s == "remote" ? "globe" : "macwindow", title: l["name"].s, state: l["state"].s,
                        lines: [ai, how, l["detail"].s].filter { !$0.isEmpty }, badge: both ? "⇄ both ways" : "", dim: !(l["active"].truthy || l["kind"].s == "remote"))
            .contextMenu { ConnectionMenu(l: l, edit: { editing = l }, delete: { deleting = l }) }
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
                    .opacity(l["active"].truthy || l["kind"].s == "remote" ? 1 : 0.8)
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
        .opacity(dim ? 0.8 : 1)
    }
}

struct IdJSON: Identifiable { let j: JSON; var id: String { j["id"].s } }

/// Run one connection action and refresh; the result goes to the notice bar.
func connectionAction(_ store: Store, _ f: @escaping () -> String) {
    store.act {
        let r = f(), bad = r.hasPrefix("FAIL ")
        return ["ok": .bool(!bad), "message": J(bad ? String(r.dropFirst(5)) : r.hasPrefix("OK ") ? String(r.dropFirst(3)) : r)]
    }
}

/// Asks before a connection is deleted, wherever that was chosen.
struct DeleteConnection: ViewModifier {
    @EnvironmentObject var store: Store
    @Binding var connection: JSON?
    func body(content: Content) -> some View {
        content.confirmationDialog("Delete \(connection?["name"].s ?? "")?", isPresented: Binding(get: { connection != nil }, set: { if !$0 { connection = nil } })) {
            Button("Delete", role: .destructive) { if let id = connection?["id"].s { connectionAction(store) { Connections.delete(id) } }; connection = nil }
        } message: { Text(connection?["kind"].s == "client" ? "Its game-studio entry is removed from the app's MCP config." : "Agents stop using it.") }
    }
}

/// Shared actions for a connection row or card.
struct ConnectionMenu: View {
    @EnvironmentObject var store: Store
    let l: JSON, edit: () -> Void, delete: () -> Void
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
            Button("Delete…", role: .destructive, action: delete)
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
