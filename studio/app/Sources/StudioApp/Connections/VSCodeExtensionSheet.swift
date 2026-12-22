// The Game Studio MCP extension in each VS Code window.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// The studio's VS Code extension in one place: versions, install/update/remove, automatic updates, and each VS Code window
/// serving it (version, answering or not, reload). Everything goes through VSCodeBridge, the same code as `studio vscode-ext`.
struct VSCodeExtensionSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var r: JSON = [:]
    @State private var busy = "Checking…"
    @State private var note = ""
    @State private var failed = false
    @State private var autoUpdate = true
    @State private var confirmRemove = false
    @State private var reloadAsk: Int?          // a window's pid, or 0 for every outdated window

    var body: some View {
        let inst = r["installed"].s, bundled = r["bundled"].s, state = r["state"].s, wins = r["windows"].arr
        let stale = wins.filter { $0["reload"].truthy }.count
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("VS Code extension").font(.title2.weight(.semibold))
                Spacer()
                if !busy.isEmpty { ProgressView().controlSize(.small); Text(busy).font(.caption).foregroundStyle(Theme.muted) }
            }
            Text("Game Studio MCP gives the studio and its agents VS Code's language tools (errors, symbols, definitions, references) from every open window.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Card {
                HStack(spacing: 8) {
                    Circle().fill(state == "ok" ? (wins.isEmpty ? Theme.warn : Theme.good) : state == "outdated" ? Theme.warn : Theme.muted).frame(width: 9, height: 9)
                    Text(r["head"].s.isEmpty ? "Checking…" : r["head"].s).font(.callout.weight(.medium)).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Chip(text: inst.isEmpty ? "not installed" : "installed \(inst)", color: inst.isEmpty ? Theme.muted : Theme.good)
                    if !bundled.isEmpty { Chip(text: "this Studio ships \(bundled)", color: state == "outdated" ? Theme.warn : Theme.muted) }
                    if !r.obj.isEmpty && !r["vscode"].truthy { Chip(text: "VS Code not found", color: Theme.bad) }
                }
                HStack(spacing: 8) {
                    Button(inst.isEmpty ? "Install" : state == "outdated" ? "Update to \(bundled)" : "Reinstall") { run(inst.isEmpty ? "Installing…" : "Updating…", "install") }
                        .buttonStyle(Pill(primary: inst.isEmpty || state == "outdated")).disabled(!r["vscode"].truthy)
                    if stale > 0 { Button("Reload \(stale) outdated window\(stale == 1 ? "" : "s")") { reloadAsk = 0 }.buttonStyle(Pill()) }
                    Button("Check now") { check() }.buttonStyle(Pill())
                    Spacer()
                    if !inst.isEmpty { Button("Remove", role: .destructive) { confirmRemove = true }.buttonStyle(Pill()) }
                }.disabled(!busy.isEmpty)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(failed ? Theme.bad : Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
            Card(title: "Settings") {
                Toggle("Let the studio and its agents use VS Code tools", isOn: Binding(get: { r["active"].truthy }, set: { on in
                    r["active"] = .bool(on)
                    connectionAction(store) { Connections.setActive("vscode-tools", on) }
                    check()
                }))
                Toggle("Update the extension automatically when Studio ships a newer one", isOn: Binding(get: { autoUpdate }, set: { on in
                    autoUpdate = on
                    store.act({
                        try Config.set("vscode.auto_update", .bool(on))
                        return ["ok": true, "message": J("VS Code extension updates are \(on ? "automatic" : "manual") now")]
                    }) { r in if !r["ok"].truthy { autoUpdate = !on } }
                }))
                Text("The studio checks the extension every few minutes while it runs and tells you when a window needs a reload.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }.toggleStyle(.switch).controlSize(.small)
            Card(title: wins.isEmpty ? "VS Code windows" : "VS Code windows (\(wins.count))") {
                if wins.isEmpty {
                    Text(inst.isEmpty ? "Install the extension, then open or reload a VS Code window." : "No window is serving the extension. Open VS Code, or reload its windows (Developer: Reload Window).")
                        .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(wins, id: \.["pid"].int) { w in windowRow(w) }
                    }
                }.frame(maxHeight: 170)
            }
            if !r["issues"].strings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(r["issues"].strings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn) }
                }.textSelection(.enabled)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 600)
        .onAppear { let saved = Config.get("vscode.auto_update"); autoUpdate = saved.isNull || saved.truthy; check() }
        .confirmationDialog("Remove the VS Code extension?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { run("Removing…", "remove") }
        } message: { Text("Agents lose VS Code's language tools until you install it again.") }
        .confirmationDialog(reloadAsk == 0 ? "Reload every outdated VS Code window?" : "Reload this VS Code window?",
                            isPresented: Binding(get: { reloadAsk != nil }, set: { if !$0 { reloadAsk = nil } }), titleVisibility: .visible) {
            Button("Reload") { let pid = reloadAsk ?? 0; run("Reloading…", "reload", window: pid == 0 ? nil : pid) }
        } message: { Text("Terminals and chats running in the window restart, including any agent session in it.") }
    }

    func windowRow(_ w: JSON) -> some View {
        let names = w["folders"].strings.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        let answers = w["responding"].truthy, old = w["reload"].truthy
        let detail = "extension \(w["version"].s) · process \(w["pid"].int)" + (answers ? "" : " · not answering") + (old ? " · needs a reload" : "")
        return HStack(spacing: 8) {
            Circle().fill(!answers ? Theme.bad : old ? Theme.warn : Theme.good).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(names.isEmpty ? "No folder open" : names).font(.callout.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(Theme.muted)
            }.help(w["folders"].strings.joined(separator: "\n"))
            Spacer()
            Button("Reload") { reloadAsk = w["pid"].int }.buttonStyle(Pill()).disabled(!busy.isEmpty)
                .help("Reload this VS Code window. Its terminals and chats restart.")
        }
    }

    /// Fresh report with one ping per window.
    func check() {
        busy = "Checking…"
        store.fetch({ VSCodeBridge.report(ping: true) }) { r = $0; busy = "" }
    }

    func run(_ label: String, _ action: String, window: Int? = nil) {
        busy = label; note = ""
        store.fetch({
            let (head, lines) = try VSCodeBridge.manage(action, window: window)
            return ["note": J(([head] + lines).joined(separator: "\n"))]
        }) { result in
            failed = !result["error"].s.isEmpty
            note = failed ? result["error"].s : result["note"].s
            store.refresh()
            // A reloaded window needs a moment to come back on a new socket.
            DispatchQueue.main.asyncAfter(deadline: .now() + (action == "reload" ? 5 : 0)) { check() }
        }
    }
}
