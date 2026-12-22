// Game Studio: the owner's window onto the studio, laid out like an AI-studio workspace: a navigation rail (home, each app,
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
        if let port = CaptureLive.requestedPort() {
            do { AppDelegate.captureLive = try CaptureLive.start(port: port).listener }
            catch { NSLog("live capture route not started: \(error)") }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }   // stays in the menu bar
}

@main
struct StudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Game Studio", id: "main") {
            ContentView().environmentObject(store)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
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
            Button("Open Game Studio") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            MasterPause(store: store)
            Button("Start studio") { store.act { ["ok": true, "message": J(try AppState.start())] } }
                .disabled(store.state["paused_all"].truthy || store.state["running"].truthy || store.state["queued"].int == 0)
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: store.state["paused_all"].truthy ? "pause.circle.fill" : store.decisions.isEmpty ? "hammer" : "exclamationmark.bubble.fill")
                .onAppear { AppDelegate.openMain = { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) } }
            if !store.decisions.isEmpty { Text("\(store.decisions.count)") }
        }
    }
}
