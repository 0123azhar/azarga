// One app that uses the studio, or one tool server of its agents: whether it works and how much it is used; opened, where it is set up and what it offers.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

struct ConnectionRow: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    let r: JSON, use: JSON
    let edit: () -> Void, delete: () -> Void
    @State private var tools = false
    private var id: String { r["id"].s }
    private var kind: String { r["kind"].s }
    private var open: Bool { store.connection == Links.key(r) }
    private var busy: Bool { store.busy.contains("check-app:\(id)") || store.busy.contains("set-\(id)") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { withAnimation(.snappy(duration: 0.2)) { store.connection = open ? "" : Links.key(r) } } label: { line.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint(open ? "Closes the details" : "Shows where it is set up and its tools")
                if kind == "remote" { Button("Open") { openPage(.remote) }.buttonStyle(Pill()).help("It is started and stopped on the Remote access page") }
                else {
                    Toggle(kind == "client" ? "Connect \(r["name"].s)" : "Use \(r["name"].s)", isOn: Binding(get: { r["active"].truthy }, set: { Links.set(store, r, $0) }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(busy).help(r["active"].truthy ? "Disconnect" : "Connect")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            if open {
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 18) {
                    if !r["trouble"].isNull { LinkTroubles(wrong: [["id": r["id"], "kind": r["kind"], "name": r["name"], "say": r["trouble"]["say"], "fix": r["trouble"]["fix"]]]) }
                    if !r["hint"].s.isEmpty { Text(.init(r["hint"].s)).font(.callout).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
                    facts
                    offered
                    buttons
                }.padding(16)
            }
        }
        .modifier(LinkFrame(open: open, bad: !r["trouble"].isNull)).id(Links.key(r))
    }

    private var line: some View {
        HStack(spacing: 12) {
            LinkIcon(r: r)
            VStack(alignment: .leading, spacing: 2) {
                Text(r["name"].s).font(.callout.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(Connections.line(r)).font(.caption).foregroundStyle(r["trouble"].isNull ? Theme.muted : Theme.warn).lineLimit(1).truncationMode(.middle)
            }.frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            if busy { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 2) {
                let n = use["calls"].int, bad = use["failed"].int
                Text(n == 0 ? "no calls" : Links.count(n, "call")).font(.callout).foregroundStyle(n == 0 ? Theme.muted : Theme.text)
                Text(bad > 0 ? "\(bad) failed, 7 days" : "in 7 days").font(.caption).foregroundStyle(bad > 0 && bad * 5 > n ? Theme.warn : Theme.muted).lineLimit(1)
            }.frame(width: 105, alignment: .leading).opacity(kind == "remote" ? 0 : 1)
            LinkState(word: Connections.word(r)).frame(width: 82, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(open ? 90 : 0))
        }
    }

    // ------------------------------------------------------------ opened
    private var facts: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            if kind == "client" {
                LinkFact("Set up in", (r["file"].s as NSString).abbreviatingWithTildeInPath) {
                    if Files.exists(r["file"].s) { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r["file"].s)]) }.buttonStyle(.borderless) }
                }
                LinkFact("Its entry", r["key"].s == "toml" ? "[mcp_servers.game-studio]" : "\(r["key"].s) › game-studio" + (r["edited"].truthy ? " (you changed where)" : ""))
                LinkFact("After a change", r["again"].s)
                LinkFact("Who thinks", r["ai"].s)
                LinkFact("Reports itself as", r["match"].s.replacingOccurrences(of: "|", with: " or "))
                if !r["rules"].s.isEmpty { LinkFact("Your organisation", "\(r["rules"].s) says which servers this app may start.") }
            } else if kind == "server" {
                LinkFact(r["builtin"].truthy ? "How" : r["target"].s.hasPrefix("http") ? "Address" : "Starts", r["builtin"].truthy ? r["how"].s : r["target"].s)
                if !r["assumes"].s.isEmpty { LinkFact("Needs", r["assumes"].s.replacingOccurrences(of: "`", with: "")) }
                if !r["secrets"].arr.isEmpty { LinkFact("Secrets", r["secrets"].strings.joined(separator: ", ") + ", in the Keychain") }
                LinkFact("Now", r["detail"].s)
            } else { LinkFact("How", r["how"].s); LinkFact("Now", r["detail"].s) }
            if !r["check"].isNull { LinkFact("Last check", "\(r["check"]["say"].s) · \(AppState.when(r["check"]["at"].dbl)) · \(r["check"]["ms"].int) ms") }
            if !use["at"].isNull { LinkFact("Last call", AppState.when(use["at"].dbl)) }
        }
    }
    @ViewBuilder private var offered: some View {
        let names = r["check"]["names"].strings
        if !names.isEmpty {
            DisclosureGroup(isExpanded: $tools) {
                FlowLayout(spacing: 6) { ForEach(names, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(Theme.text).padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(Theme.raised)) } }.padding(.top, 8)
            } label: { Text(Links.count(names.count, "tool")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text) }
        }
    }
    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            if kind == "remote" { Button("Remote access…") { openPage(.remote) }.buttonStyle(Pill(primary: true)) }
            else {
                if r["active"].truthy { Button(busy ? "Checking…" : "Check now") { store.check(Links.check(r)) }.buttonStyle(Pill()).disabled(busy) }
                if kind == "client", r["active"].truthy { Button("Write its entry again") { store.check(Links.check(r), "repair") }.buttonStyle(Pill()).disabled(busy).help("As this studio needs it. What you added to the entry stays.") }
                if id == "vscode-tools" { Button("VS Code extension…") { store.vscodeSheet = true }.buttonStyle(Pill()) }
                if kind == "client" || !r["builtin"].truthy { Button("Configure…", action: edit).buttonStyle(Pill()) }
                Spacer(minLength: 8)
                Button("Remove…", action: delete).buttonStyle(Pill())
            }
        }
    }
}
