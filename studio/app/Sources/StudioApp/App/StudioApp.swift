// Azarga: the owner's window onto the studio, laid out like an AI-studio workspace: a navigation rail (home, each app,
// usage), a centre workspace with a prompt-style composer for new work, and a "Run settings" panel for providers, models and
// effort. All data and actions come from StudioCore.AppState (see Store.swift). Folders follow the window: App (window, sidebar,
// store), Design (shared look and helpers), then one folder per area; Pages holds the screens that need only one file.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opens the main window; set by the always-alive menu bar item, since SwiftUI's openWindow is only reachable from a view.
    static var openMain: (() -> Void)?
    /// The files with an edit that is not saved; set in the same place.
    static var unsavedEdits: (() -> [FileEditor])?

    /// `studio ui` / Dock click while running with the window closed: bring the window back instead of doing nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppDelegate.openMain?() }
        return true
    }

    /// The opt-in live capture route (STUDIO_CAPTURE_LIVE or capture.live_port), kept open while the app runs.
    static var captureLive: HTTPListener?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)                  // also when run as a bare binary, outside the .app bundle
        NSApp.activate(ignoringOtherApps: true)
        if AppBundle.misplaced { offerToMove() }
        if let port = CaptureLive.requestedPort() {
            do { AppDelegate.captureLive = try CaptureLive.start(port: port).listener }
            catch { NSLog("live capture route not started: \(error)") }
        }
    }

    /// The settings of Claude Code, Codex and the phone service name the `studio` command inside the app. Where a downloaded app first runs from, that path is
    /// gone with the next start.
    @MainActor private func offerToMove() {
        let ask = NSAlert()
        ask.messageText = "Move \(AppBundle.name) to your Applications folder?"
        ask.informativeText = "It still runs from the place it was downloaded to. Claude Code, Codex and your phone reach the studio through the app, and lose it from there."
        for title in ["Move and Reopen", "Not Now"] { ask.addButton(withTitle: title) }
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        do { Self.reopen(try AppBundle.move()) } catch { NSAlert(error: error).runModal() }
    }

    /// Quits, and opens the app at this path once this process has ended.
    @MainActor static func reopen(_ app: String) {
        guard settleEdits() else { return }
        Sh.detach(["/bin/sh", "-c", "for i in $(seq 100); do kill -0 \(getpid()) 2>/dev/null || break; sleep 0.1; done; exec /usr/bin/open \"$0\"", app], env: ProcessInfo.processInfo.environment)
        NSApp.terminate(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }   // stays in the menu bar

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { Self.settleEdits() ? .terminateNow : .terminateCancel }

    /// Ask what happens to edits in the Files tab before they are lost. False: the app has to stay open.
    @MainActor static func settleEdits() -> Bool {
        let edits = unsavedEdits?() ?? [], names = edits.compactMap(\.file.name)
        guard !edits.isEmpty else { return true }
        let ask = NSAlert()
        ask.messageText = edits.count == 1 ? "Save your changes to \((names[0] as NSString).lastPathComponent)?" : "Save your changes to \(edits.count) files?"
        ask.informativeText = names.joined(separator: "\n") + "\n\nThey are lost if you don't save them."
        for title in ["Save", "Cancel", "Don't Save"] { ask.addButton(withTitle: title) }
        switch ask.runModal() {
        case .alertFirstButtonReturn:
            let failed = edits.filter { !$0.file.save() }
            guard !failed.isEmpty else { return true }
            let sorry = NSAlert()
            sorry.alertStyle = .warning
            sorry.messageText = "Not saved, so Azarga stays open."
            sorry.informativeText = failed.map(\.file.note).joined(separator: "\n")
            sorry.runModal()
            return false
        case .alertThirdButtonReturn:
            for edit in edits { edit.file.revert() }
            return true
        default: return false
        }
    }
}

struct StudioApp: App {
    @MainActor static var first = Page.home
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Azarga", id: "main") {
            ContentView(page: Self.first).environmentObject(store)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { store.background({ ["ok": true, "message": J(try AppUpdate.check())] }) { store.say($0); store.refresh() } }
            }
        }
        WindowGroup("Platform", id: "platform", for: PlatformRef.self) { $ref in     // one window per app + OS
            if let ref { PlatformWindow(ref: ref).environmentObject(store) }
        }
        .defaultSize(width: 980, height: 560)
        WindowGroup("Code", id: "code", for: CodeRef.self) { $ref in              // the code behind one chart step
            if let ref { CodeWindow(ref: ref).environmentObject(store) }
        }
        .defaultSize(width: 1100, height: 700)
        WindowGroup("Terminal", id: "terminal", for: Int.self) { $id in           // one terminal per work item
            if let id { WorkTerminalWindow(id: id).environmentObject(store) }
        }
        .defaultSize(width: 900, height: 560)
        MenuBarExtra {
            Text(store.state["status"].s)
            if !store.decisions.isEmpty { Text("\(store.decisions.count) item(s) need your decision") }
            Divider()
            Button("Open Azarga") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            MasterPause(store: store)
            Button("Start studio") { store.act { ["ok": true, "message": J(try AppState.start())] } }
                .disabled(!store.state["can_start"].truthy)
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: store.state["paused_all"].truthy ? "pause.circle.fill" : store.decisions.isEmpty ? "hammer" : "exclamationmark.bubble.fill")
                .onAppear {
                    AppDelegate.openMain = { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
                    AppDelegate.unsavedEdits = { store.unsavedEdits }
                }
            if !store.decisions.isEmpty { Text("\(store.decisions.count)") }
        }
    }
}
