// First-run guidance: what this Mac still needs (StudioCore.Setup) and how to get it. Shown on Home as a banner and a checklist sheet.
import AppKit
import StudioCore
import SwiftUI

/// Home banner while required or recommended tools are missing.
struct SetupBanner: View {
    let setup: JSON
    let open: () -> Void
    var body: some View {
        let required = setup["required_missing"].int, names = setup["items"].arr.filter { !$0["ok"].truthy && $0["need"].s != "optional" }.map { $0["name"].s }
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: required > 0 ? "exclamationmark.triangle.fill" : "info.circle.fill").font(.title3).foregroundStyle(required > 0 ? Theme.warn : Theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(required > 0 ? "Finish setting up this Mac" : "Recommended tools are missing").font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                Text((required > 0 ? "The studio cannot run work yet. Missing: " : "The studio works, with fewer features. Missing: ") + names.joined(separator: ", ") + ".")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(action: open) { Label("Show how to install", systemImage: "checklist") }.buttonStyle(Pill(primary: required > 0))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke((required > 0 ? Theme.warn : Theme.accent).opacity(0.6)))
    }
}

/// The checklist: every outside tool, whether it was found, why it is needed and the command or button that installs it.
struct SetupSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var providers = false
    @State private var checking = false
    static let groups = [("required", "Required", "The studio cannot run work without these."),
                         ("recommended", "Recommended", "The studio runs without them, but everyday features will fail."),
                         ("optional", "Optional", "Each is needed only for the feature it names.")]

    var body: some View {
        let setup = store.state["setup"], items = setup["items"].arr
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Setup checklist").font(.title2.weight(.semibold))
                Spacer()
                Chip(text: setup["missing"].int == 0 ? "everything installed" : "\(items.count - setup["missing"].int) of \(items.count) installed",
                     color: setup["required_missing"].int > 0 ? Theme.warn : Theme.good)
            }
            Text("Tools from other companies that the studio uses on this Mac. Work from top to bottom: later tools are installed with earlier ones. Commands go into Terminal; copy one, paste it there and press Return. Nothing is installed without you.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Self.groups, id: \.0) { g in
                        let rows = items.filter { $0["need"].s == g.0 }
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(g.1).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                                Text(g.2).font(.caption).foregroundStyle(Theme.muted)
                                ForEach(rows, id: \.["id"].s) { row($0) }
                            }
                        }
                    }
                }
            }
            HStack {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")) } label: { Label("Open Terminal", systemImage: "terminal") }
                    .buttonStyle(Pill())
                Button { recheck() } label: { Label(checking ? "Checking…" : "Check again", systemImage: "arrow.clockwise") }.buttonStyle(Pill()).disabled(checking)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 700, height: 660)
        .sheet(isPresented: $providers, onDismiss: { recheck() }) { ProviderManager().environmentObject(store) }
    }

    func row(_ i: JSON) -> some View {
        let ok = i["ok"].truthy, required = i["need"].s == "required"
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : required ? "exclamationmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok ? Theme.good : required ? Theme.warn : Theme.muted).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(i["name"].s).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                Text(i["why"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if !i["found"].s.isEmpty {
                    Text(verbatim: "found: " + i["found"].s).font(.caption2.monospaced()).foregroundStyle(ok ? Theme.good : Theme.warn).textSelection(.enabled)
                }
                if !ok {
                    if !i["note"].s.isEmpty { Text(i["note"].s).font(.caption).foregroundStyle(Theme.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true) }
                    if !i["fix"].s.isEmpty {
                        HStack(spacing: 8) {
                            Text(verbatim: i["fix"].s).font(.caption.monospaced()).foregroundStyle(Theme.text).textSelection(.enabled).lineLimit(2)
                                .padding(.horizontal, 8).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                            Button {
                                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(i["fix"].s, forType: .string)
                                store.say("Copied. Paste it into Terminal and press Return.")
                            } label: { Label("Copy", systemImage: "doc.on.doc") }.buttonStyle(.borderless)
                        }
                    }
                }
                HStack(spacing: 12) {
                    if i["action"].s == "providers" { Button { providers = true } label: { Label(ok ? "Manage providers" : "Install and sign in…", systemImage: "cpu") }.buttonStyle(.borderless) }
                    if i["action"].s == "vscode", ok { Button { dismiss(); store.vscodeSheet = true } label: { Label("VS Code extension…", systemImage: "puzzlepiece.extension") }.buttonStyle(.borderless) }
                    if !ok, let u = URL(string: i["link"].s), !i["link"].s.isEmpty {
                        Button { NSWorkspace.shared.open(u) } label: { Label(u.scheme == "macappstore" ? "Open in App Store" : "Website", systemImage: "arrow.up.right.square") }.buttonStyle(.borderless)
                    }
                }.font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
    }

    func recheck() {
        checking = true
        store.fetch({ Setup.invalidate(); return Setup.report(wait: true) }) { _ in checking = false; store.refresh() }
    }
}
