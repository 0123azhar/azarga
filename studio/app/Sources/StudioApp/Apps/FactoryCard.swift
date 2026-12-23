// The app's factory: whether issues become pull requests, who merges them, and where each one is.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

struct FactoryCard: View {
    let slug: String, f: JSON
    @EnvironmentObject var store: Store
    @State private var confirmAuto = false
    @State private var reading: IssueToRead?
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
                line("#\(i["issue"].int)", i["title"].s, "Waits, because \(i["who"].s). Read it before you let agents work on it.", color: Theme.warn, url: i["url"].s) {
                    Button { read(i["issue"].int) } label: { Label("Read", systemImage: "doc.text") }.buttonStyle(Pill())
                        .disabled(store.busy.contains(key)).accessibilityLabel("Read issue #\(i["issue"].int)")
                }
            }
            ForEach(rows, id: \.["id"].int) { r in
                line(r["pr"].isNull ? "–" : "#\(r["pr"].int)", r["title"].s, r["words"].s + (r["note"].s.isEmpty ? "" : ": \(r["note"].s)"), color: color(r["state"].s), url: r["url"].s) { EmptyView() }
            }
            if mode != .off, waiting.isEmpty, rows.isEmpty {
                Text("Nothing yet. Label an issue “\(f["label"].s)” on GitHub, or describe new work below.").font(.callout).foregroundStyle(Theme.muted)
            }
        }
        .sheet(item: $reading) { i in IssueSheet(slug: slug, i: i.issue, key: key).environmentObject(store) }
        .confirmationDialog("Let the studio merge into \(base.isEmpty ? "the main branch" : base) without asking?", isPresented: $confirmAuto) {
            Button("Turn on Auto") { set(.auto) }
        } message: {
            Text("It merges a pull request once its checks have passed on top of the current \(base.isEmpty ? "main branch" : base), and takes it back when the checks fail there. "
                 + "Changes to workflows and to the instructions of agents still wait for you.")
        }
    }

    private var key: String { "factory:\(slug)" }
    private func set(_ m: Factory.Mode) { let slug = slug; store.act(key: key) { AppState.setFactory(slug, m) } }

    private func read(_ n: Int) {
        let slug = slug
        store.act(key: key) { AppState.readIssue(slug, n) } done: { r in if r["ok"].truthy { reading = IssueToRead(issue: r) } }
    }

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

private struct IssueToRead: Identifiable {
    let issue: JSON
    var id: String { issue["code"].s }
}

/// An issue that somebody else wrote, as the agents would get it. What the owner lets through here is this very text: when it changes on GitHub
/// before the click, the click fails.
struct IssueSheet: View {
    let slug: String, i: JSON, key: String
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(i["title"].s).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text((i["who"].s.isEmpty ? "" : "Issue #\(i["issue"].int): \(i["who"].s). ") + "This is all that the agents get. They can run commands on this Mac, so look for anything in it that asks for more than the change itself.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(firstNonEmpty(i["text"].s, "It has no description.")).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(minHeight: 120, maxHeight: 420).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Let agents work on it") {
                    let slug = slug, n = i["issue"].int, code = i["code"].s
                    store.act(key: key) { AppState.takeIssue(slug, n, code) }
                    dismiss()
                }
                .buttonStyle(Pill(primary: true))
            }
        }
        .padding(22).frame(width: 560)
    }
}
