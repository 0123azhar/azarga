// The pages and the sidebar that opens them.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

enum Page: Hashable { case home, connections, usage, specialists, remote, chat, security, agent, restorePoints, knowledge, diagnostics, guide, components, app(String)

    var title: String {
        switch self {
        case .home, .app: return "Home"
        case .connections: return "Connections"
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
        case .connections: return "connections"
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

    /// The names of all pages. `app` is the first app.
    static let ids = ["home", "app", "connections", "usage", "specialists", "remote", "chat", "security", "agent", "restore", "knowledge", "diagnostics", "guide", "components"]

    /// The screen a guide entry opens ("app" = the first app, since the entry is not about one in particular).
    static func named(_ id: String, firstApp: String?) -> Page {
        switch id {
        case "connections": return .connections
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
                    RailRow(title: a["name"].s, icon: a["work"].arr.contains { $0["state"].s == "running" } ? "hammer.fill" : a["state"].s == "active" ? "app.badge" : "pause.circle", page: "app")
                        .badge(Question.about(a["slug"].s, in: s).count).tag(Page.app(a["slug"].s))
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
                RailRow(title: "Connections", icon: "point.3.connected.trianglepath.dotted", page: "connections").badge(s["connections"]["attention"].arr.count).tag(Page.connections)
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
                Label("Components", systemImage: "square.stack.3d.up")     // tag last: inside a badge the list does not find it, and the row cannot be selected
                    .badge(Components.all.filter { $0.toggle != nil && !Components.isOn($0.id) }.count).tag(Page.components)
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
