// What the parts of the Connections page share: how a row looks for its state, the button that puts a trouble right, and Home's short version.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// Opens a page of the window from anywhere on another one (set by ContentView).
struct OpenPageKey: EnvironmentKey { static let defaultValue: (Page) -> Void = { _ in } }
extension EnvironmentValues {
    var openPage: (Page) -> Void { get { self[OpenPageKey.self] } set { self[OpenPageKey.self] = newValue } }
}

enum Links {
    /// The name of a row on the page. An app and an agent can have the same id.
    static func key(_ r: JSON) -> String { "\(r["kind"].s):\(r["id"].s)" }
    /// What a check of the row is called.
    static func check(_ r: JSON) -> String { r["kind"].s == "agent" ? "agent:\(r["id"].s)" : "app:\(r["id"].s)" }

    static func color(_ word: String) -> Color {
        switch word {
        case "live", "ready": return Theme.good
        case "waits": return Theme.warn
        case "needs you": return Theme.bad
        default: return Theme.muted
        }
    }
    static func symbol(_ r: JSON) -> String {
        switch (r["kind"].s, r["id"].s) {
        case ("agent", _): return "cpu"
        case ("remote", _): return "globe"
        case ("server", "github"): return "arrow.triangle.branch"
        case ("server", "xcode-tools"): return "hammer"
        case ("server", "vscode-tools"): return "chevron.left.forwardslash.chevron.right"
        case ("server", _): return "server.rack"
        case (_, "vscode"), (_, "xcode"), (_, "zed"), (_, "cursor"), (_, "windsurf"), (_, "kiro"): return "chevron.left.forwardslash.chevron.right"
        case (_, "claude-desktop"), (_, "lmstudio"): return "macwindow"
        default: return "terminal"
        }
    }
    static func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }

    /// Run one connection action and refresh; the result goes to the notice bar.
    static func act(_ store: Store, key: String? = nil, _ f: @escaping () -> String, done: ((Bool) -> Void)? = nil) {
        store.act(key: key, {
            let r = f(), bad = r.hasPrefix("FAIL ")
            return ["ok": .bool(!bad), "message": J(bad ? String(r.dropFirst(5)) : r.hasPrefix("OK ") ? String(r.dropFirst(3)) : r)]
        }, done: { done?($0["ok"].truthy) })
    }

    /// Switch a connection on or off. One that is switched on proves at once that it works.
    static func set(_ store: Store, _ r: JSON, _ on: Bool) {
        let id = r["id"].s
        if on { store.check("app:\(id)", "on") } else { act(store, key: "set-\(id)") { Connections.setActive(id, false) } }
    }
}

/// The app's own icon, as the Finder shows it, or a symbol for what has none.
struct LinkIcon: View {
    let r: JSON
    var size: CGFloat = 24
    var body: some View {
        if r["app"].s.isEmpty { Image(systemName: Links.symbol(r)).foregroundStyle(Theme.accent).frame(width: size) }
        else { Image(nsImage: NSWorkspace.shared.icon(forFile: r["app"].s)).resizable().frame(width: size, height: size).accessibilityHidden(true) }
    }
}

/// The state in a word, with its colour. A ring is ready, a full dot is in use now.
struct LinkState: View {
    let word: String
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(word == "ready" || word == "off" ? .clear : Links.color(word)).overlay(Circle().stroke(Links.color(word), lineWidth: 2)).frame(width: 9, height: 9)
            Text(word).font(.caption.weight(.medium)).foregroundStyle(word == "ready" ? Theme.text : Links.color(word)).lineLimit(1)
        }.accessibilityElement(children: .combine)
    }
}

/// What puts a trouble right, as a button: at once where nothing has to be asked, else where the owner is asked.
struct FixButton: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    let t: JSON                                 // id, kind, fix
    var body: some View {
        let id = t["id"].s, app = "app:\(id)"
        Group {
            switch t["fix"].s {
            case "repair": Button("Repair") { store.check(app, "repair") }
            case "check": Button("Check again") { store.check(Links.check(t)) }
            case "install": Button("Install…") { show(); store.setUp(id, install: true) }
            case "signin": Button("Sign in…") { show(); store.setUp(id, install: false) }
            default: Button("Open") { show() }
            }
        }
        .buttonStyle(Pill(primary: true)).disabled(store.busy.contains("check-\(app)") || store.busy.contains("check-\(Links.check(t))"))
    }
    private func show() { store.connection = Links.key(t); store.reveal = store.connection; openPage(.connections) }
}

/// What needs the owner, one line each.
struct LinkTroubles: View {
    let wrong: [JSON]
    var body: some View {
        ForEach(wrong.indices, id: \.self) { i in
            let t = wrong[i]
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t["name"].s + (t["kind"].s == "agent" ? "" : t["kind"].s == "server" ? ", tools" : ", app")).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                    Text(t["say"].s).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                FixButton(t: t)
            }
        }
    }
}

/// Home's line about the connections. The page has the rest.
struct ConnectionsSummary: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    var body: some View {
        let b = store.state["connections"], wrong = b["attention"].arr, rows = b["rows"].arr
        let agents = b["agents"].arr.filter { $0["active"].truthy }, ready = agents.filter { Connections.word($0) == "ready" }.count
        let apps = rows.filter { $0["kind"].s != "server" && $0["active"].truthy }, live = apps.filter { Connections.word($0) == "live" }.count
        Card {
            HStack(spacing: 18) {
                fact("cpu", agents.isEmpty ? "No agent yet" : ready == agents.count ? "\(Links.count(ready, "agent")) ready" : "\(ready) of \(Links.count(agents.count, "agent")) ready")
                fact("macwindow", apps.isEmpty ? "No app uses the studio" : Links.count(apps.count, "app") + (live > 0 ? ", \(live) live" : ""))
                fact("wrench.and.screwdriver", Links.count(rows.filter { $0["kind"].s == "server" && $0["active"].truthy }.count, "tool server"))
                Spacer(minLength: 8)
                Button { openPage(.connections) } label: { Label("Connections", systemImage: "point.3.connected.trianglepath.dotted") }.buttonStyle(Pill())
            }
            if !wrong.isEmpty { Divider().overlay(Theme.line); LinkTroubles(wrong: wrong) }
        }
    }
    private func fact(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.callout).foregroundStyle(Theme.text).lineLimit(1)
    }
}

/// Asks before a connection is deleted, wherever that was chosen.
struct DeleteConnection: ViewModifier {
    @EnvironmentObject var store: Store
    @Binding var connection: JSON?
    func body(content: Content) -> some View {
        content.confirmationDialog("Remove \(connection?["name"].s ?? "")?", isPresented: Binding(get: { connection != nil }, set: { if !$0 { connection = nil } })) {
            Button("Remove", role: .destructive) { if let id = connection?["id"].s { Links.act(store) { Connections.delete(id) } }; connection = nil }
        } message: { Text(connection?["kind"].s == "client" ? "The studio's entry is taken out of the app's config file. The app itself stays as it is." : "Agents no longer get its tools.") }
    }
}

/// One fact of an opened row: its name on the left, what it is on the right.
struct LinkFact<More: View>: View {
    let name: String, text: String
    @ViewBuilder var more: More
    init(_ name: String, _ text: String, @ViewBuilder more: () -> More = { EmptyView() }) { self.name = name; self.text = text; self.more = more() }
    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Theme.muted).gridColumnAlignment(.leading)
            HStack(spacing: 8) { if !text.isEmpty { Text(verbatim: text).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }; more }
        }.font(.callout)
    }
}

/// The frame of a row that opens in place.
struct LinkFrame: ViewModifier {
    let open: Bool, bad: Bool
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface.opacity(0.82)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(open ? Theme.accent.opacity(0.6) : bad ? Theme.bad.opacity(0.5) : Theme.line))
    }
}
