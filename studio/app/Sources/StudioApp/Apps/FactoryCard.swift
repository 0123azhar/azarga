// The app's factory: whether issues become pull requests, who merges them, and where each one is.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

struct FactoryCard: View {
    let slug: String, f: JSON
    @EnvironmentObject var store: Store
    @State private var confirmAuto = false
    private var mode: Factory.Mode { Factory.Mode(rawValue: f["mode"].s) ?? .off }

    var body: some View {
        let base = f["base"].s, waiting = f["waiting"].arr, rows = f["rows"].arr
        Card(title: "Factory", component: "factory") {
            HStack(spacing: 10) {
                Picker("Factory", selection: Binding(get: { mode }, set: { $0 == .auto ? confirmAuto = true : set($0) })) {
                    Text("Off").tag(Factory.Mode.off); Text("Trial").tag(Factory.Mode.trial); Text("Auto").tag(Factory.Mode.auto)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(store.busy.contains(key))
                Text(what).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if mode != .off {
                    Button { store.act { AppState.checkFactory() } } label: { Label("Check now", systemImage: "arrow.clockwise") }
                        .buttonStyle(Pill()).help("Looks for new issues and at the open pull requests. The studio does this every minute while it runs or this window is open.")
                }
            }
            if !f["trouble"].s.isEmpty {
                Label(f["trouble"].s, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(waiting, id: \.["issue"].int) { i in
                line("#\(i["issue"].int)", i["title"].s, "Waits, because \(i["who"].s). \(i["changed"].truthy ? "Its text has changed: read it again" : "Read it") before you let agents work on it.", color: Theme.warn, url: i["url"].s) {
                    Button { store.act { AppState.takeIssue(slug, i["issue"].int) } } label: { Label("Take", systemImage: "tray.and.arrow.down") }.buttonStyle(Pill())
                        .accessibilityLabel("Take issue #\(i["issue"].int)")
                }
            }
            ForEach(rows, id: \.["id"].int) { r in
                line(r["pr"].isNull ? "–" : "#\(r["pr"].int)", r["title"].s, r["words"].s + (r["note"].s.isEmpty ? "" : ": \(r["note"].s)"), color: color(r["state"].s), url: r["url"].s) { EmptyView() }
            }
            if mode != .off, waiting.isEmpty, rows.isEmpty {
                Text("Nothing yet. Label an issue “\(f["label"].s)” on GitHub, or describe new work below.").font(.callout).foregroundStyle(Theme.muted)
            }
        }
        .confirmationDialog("Let the studio merge into \(base.isEmpty ? "the main branch" : base) without asking?", isPresented: $confirmAuto) {
            Button("Turn on Auto") { set(.auto) }
        } message: {
            Text("It merges a pull request once its checks have passed on top of the current \(base.isEmpty ? "main branch" : base), and takes it back when the checks fail there. "
                 + "Changes to workflows and to the instructions of agents still wait for you.")
        }
    }

    private var key: String { "factory:\(slug)" }
    private func set(_ m: Factory.Mode) { let slug = slug; store.act(key: key) { AppState.setFactory(slug, m) } }

    private var what: String {
        switch mode {
        case .off: "Turns labelled GitHub issues into pull requests."
        case .trial: "Issues labelled “\(f["label"].s)” become pull requests. You approve each merge."
        case .auto: "Issues labelled “\(f["label"].s)” become pull requests. The studio merges what holds up."
        }
    }

    private func color(_ state: String) -> Color {
        switch state {
        case "merged", "landed": Theme.good
        case "yours", "reverting", "reverted": Theme.warn
        case "closed": Theme.muted
        default: Theme.accent
        }
    }

    private func line(_ number: String, _ title: String, _ words: String, color: Color, url: String, @ViewBuilder more: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number).monospacedDigit().foregroundStyle(Theme.muted).frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.text).lineLimit(2)
                Text(words).font(.caption).foregroundStyle(color).lineLimit(3).textSelection(.enabled).help(words)
            }
            Spacer(minLength: 8)
            more()
            if let u = URL(string: url), url.hasPrefix("https://") {
                Button { NSWorkspace.shared.open(u) } label: { Label("Open", systemImage: "arrow.up.right.square") }.buttonStyle(Pill())
                    .accessibilityLabel("Open \(number) on GitHub")
            }
        }
        .font(.callout)
    }
}
