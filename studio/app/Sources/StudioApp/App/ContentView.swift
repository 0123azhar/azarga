// The window: sidebar, page and Run settings, with the toolbar's device light, pause switch and usage questions.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// VS Code-like three panes in Apple's own containers: a resizable sidebar, the page filling the centre, and Run settings as a
/// resizable inspector (both sides start at the same width; the toolbar toggles each, and the window can go full screen).
struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var page: Page
    @AppStorage("runSettingsShown") private var settings = true
    @State private var width: CGFloat = 1440
    /// A narrow window keeps its room for the page: with Run settings beside it, titles and buttons were cut.
    private var settingsFit: Bool { width >= Self.settingsWidth }
    private static let settingsWidth: CGFloat = 1180
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var scope = Scope()
    @State private var focus: String?
    @AppStorage(Origins.key) private var originsShown = Origins.atFirst

    /// What the page is about, which the panel beside it follows.
    private var place: Scope { if case .app(let slug) = page { return Scope(app: slug) }; return page == .specialists ? scope : Scope() }

    init(page: Page = .home) { _page = State(initialValue: page) }

    var body: some View {
        let s = store.state
        let app = s["apps"].arr.first { if case .app(let slug) = page { return $0["slug"].s == slug }; return false }
        NavigationSplitView(columnVisibility: $columns) {
            Rail(page: $page)
                .navigationSplitViewColumnWidth(min: 200, ideal: 270, max: 420)
                .sheet(isPresented: $store.newApp) { NewAppSheet { page = .app($0) }.environmentObject(store) }
        } detail: {
            detail(s, app)
                .navigationTitle(app?["name"].s ?? page.title)
                .inspector(isPresented: Binding(get: { settings && settingsFit }, set: { if settingsFit { settings = $0 } })) {
                    RunSettings(page: $page, scope: $scope, place: place).inspectorColumnWidth(min: 220, ideal: 270, max: 480)
                }
                .toolbar { toolbar(s) }
        }
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(minWidth: 900, minHeight: 560)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: s["apps"].arr.count) {          // the selected app was removed: fall back to Home
            if case .app = page, app == nil { page = .home }
        }
        .modifier(CrewPlace(place: place, shown: page == .specialists || (settings && settingsFit)))
        .modifier(UsageFallbackAsk())
        .environment(\.openComponent) { id in focus = id; page = .components }
        .environment(\.openPage) { page = $0 }
    }

    /// The page of the specialist has to be built before it can be scrolled.
    private func reveal(_ reader: ScrollViewProxy) {
        guard let name = store.reveal else { return }
        store.reveal = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { reader.scrollTo(name, anchor: .top) } }
    }

    func detail(_ s: JSON, _ app: JSON?) -> some View {
        VStack(spacing: 0) {
            if DemoNote.shown { DemoNote() }
            NoticeBar()
            ScrollViewReader { reader in ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !s["error"].s.isEmpty { Text(s["error"].s).foregroundStyle(Theme.bad) }
                    if store.loaded, page != .components { PageOrigins(page: app == nil ? page.id : "app") }
                    if !store.loaded { ProgressView().frame(maxWidth: .infinity) }
                    else if page == .components { ComponentsPage(focus: $focus) }
                    else if let app { AppPage(app: app) { scope = Scope(app: app["slug"].s); page = .specialists } }
                    else if page == .connections { ConnectionsPage() }
                    else if page == .usage { UsagePage() }
                    else if page == .specialists { SpecialistsPage(scope: $scope) }
                    else if page == .remote { RemotePage() }
                    else if page == .chat { ChatPage() }
                    else if page == .agent { AgentPage() }
                    else if page == .security { SecurityPage() }
                    else if page == .restorePoints { RestorePointsPage() }
                    else if page == .knowledge { KnowledgePage() }
                    else if page == .diagnostics { DiagnosticsPage() }
                    else if page == .guide { GuidePage { page = Page.named($0, firstApp: s["apps"].arr.first?["slug"].s) } }
                    else { HomePage(page: $page) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .onChange(of: store.watched) { withAnimation { reader.scrollTo("track", anchor: .top) } }
            .onChange(of: store.reveal, initial: true) { reveal(reader) }      // asked for on another page, it is there before this one is
            .id(page) }                                  // each page opens at its beginning, and one app's half-done choices never show on another's
            if let app {
                Composer(slug: app["slug"].s, oses: app["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s }).id(app["slug"].s)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StudioBackdrop())
    }

    @ToolbarContentBuilder func toolbar(_ s: JSON) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            DeviceLight(signal: store.device) { store.refreshDevice() }
            if case .app(let slug) = page {
                Button { store.runOnDevices(slug) } label: {
                    Label(store.deviceRunning ? "Running…" : "Run on iPhone/iPad", systemImage: store.deviceRunning ? "hourglass" : "iphone.and.arrow.forward")
                }
                .disabled(store.deviceRunning || store.device["state"].s != "ready")
                .help("Builds the current scheme and runs it on every connected iPhone and iPad.")
            }
            if s["paused_all"].truthy { Chip(text: "ALL PAUSED", color: Theme.warn, filled: true) }
            MasterPause(store: store, toolbar: true)
            Button { store.act { ["ok": true, "message": J(try AppState.start())] } } label: { Label("Start studio", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent).tint(Theme.prominent)
                .disabled(!s["can_start"].truthy)
                .help("Runs queued work now. \(s["queued"].int) item(s) queued.")
            Button {
                store.act {
                    let d = try RunDump.make()
                    DispatchQueue.main.async {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(RunDump.prompt(d), forType: .string)
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: d)])
                    }
                    let problems = RunDump.summary(d).filter { $0.hasPrefix("✗") }.count
                    return ["ok": true, "message": J("Debug bundle exported (its triage found \(problems) problem\(problems == 1 ? "" : "s")); prompt copied")]
                }
            } label: { Label("Debug export", systemImage: "stethoscope") }
                .help("Debug export: a triage, the whole database (secrets redacted), logs, traces and a replay script in one folder for an outside AI agent; shows it in Finder and copies a prompt")
            Toggle(isOn: $originsShown) { Label("Origins", systemImage: "square.stack.3d.up") }
                .help(originsShown ? "Hide where each part comes from (Studio, SwilChain, plugin, outside tool)" : "Show where each part comes from (Studio, SwilChain, plugin, outside tool)")
            Button { settings.toggle() } label: { Label("Run settings", systemImage: "sidebar.trailing") }
                .disabled(!settingsFit)
                .help(!settingsFit ? "Make the window wider to see Run settings beside the page" : settings ? "Hide Run settings" : "Show Run settings")
        }
    }
}

/// Keeps the crew that the store reads at the place the page is about.
private struct CrewPlace: ViewModifier {
    @EnvironmentObject var store: Store
    let place: Scope, shown: Bool
    func body(content: Content) -> some View {
        content.onChange(of: place, initial: true) { store.crewScope = place }
            .onChange(of: shown, initial: true) { store.crewShown = shown }
    }
}

/// Top-bar light for the connected iPhones/iPads (each named with its own dot; hover lists the reasons): glows green when a signed device run would work, red with the reason when it
/// would fail on signing/provisioning, grey when none is connected. Click to re-check now.
struct DeviceLight: View {
    let signal: JSON
    let recheck: () -> Void
    @Environment(\.accessibilityDifferentiateWithoutColor) private var shapes
    /// The dot, or a symbol of the same size for who asks macOS not to tell things by colour alone.
    @ViewBuilder private func dot(_ c: Color, glow: Bool) -> some View {
        if shapes, c != Theme.muted { Image(systemName: glow ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(c) }
        else { Circle().fill(c).frame(width: 9, height: 9).shadow(color: glow ? c.opacity(0.8) : .clear, radius: 5) }
    }
    private var spoken: String {
        let devices = signal["devices"].arr.map { "\($0["name"].s): \($0["state"].s == "ready" ? "ready" : "not ready")" }
        return devices.isEmpty ? firstNonEmpty(signal["title"].s, "Checking device") : devices.joined(separator: ", ")
    }
    var body: some View {
        let st = signal["state"].s
        let c = st == "ready" ? Theme.good : st == "blocked" ? Theme.bad : Theme.muted
        Button(action: recheck) {
            HStack(spacing: 6) {
                Image(systemName: "iphone").font(.caption)
                let devs = signal["devices"].arr
                if devs.isEmpty {
                    dot(c, glow: st == "ready")
                    Text(signal.isNull || st.isEmpty ? "Checking device…" : signal["title"].s).font(.caption.weight(.medium)).lineLimit(1)
                } else {
                    ForEach(Array(devs.enumerated()), id: \.offset) { _, d in
                        let ok = d["state"].s == "ready"
                        dot(ok ? Theme.good : Theme.bad, glow: ok)
                        Text(d["name"].s).font(.caption.weight(.medium)).lineLimit(1)
                    }
                }
            }
            .foregroundStyle(st == "none" || st.isEmpty ? Theme.muted : Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(c.opacity(0.12)))
            .overlay(Capsule().stroke(c.opacity(st == "ready" ? 0.8 : 0.4)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken).accessibilityHint("Checks the devices again")
        .help(signal["detail"].s.isEmpty ? "Checking the connected device…" : signal["detail"].s + " Click to re-check.")
    }
}

/// Popup when the free Keychain usage read failed and the owner's fallback setting is "ask".
struct UsageFallbackAsk: ViewModifier {
    @EnvironmentObject var store: Store
    @State private var answered: Set<String> = []

    func body(content: Content) -> some View {
        let asks = store.state["usage_ask"].obj
        let p = asks.keys.sorted().first { !answered.contains("\($0):\(asks[$0]!["ts"].dbl)") }
        let a = p.map { asks[$0]! } ?? .null
        let name = p == "claude" ? "Claude" : "ChatGPT (Codex)"
        let off = p != nil && !Components.isOn("usage_sign_in")
        return content.alert(off ? "Read \(name) usage another way?" : "\(name) usage couldn't be read from the Keychain", isPresented: Binding(get: { p != nil }, set: { _ in })) {
            if let p {
                let answer = { (c: String) in
                    answered.insert("\(p):\(a["ts"].dbl)")
                    store.act { try Quota.answerFallback(p, c) }
                }
                Button("Fall back this time") { answer("once") }
                Button("Always fall back") { answer("always") }
                Button("Never fall back") { answer("never") }
                Button("Not now", role: .cancel) { answer("later") }
            }
        } message: {
            Text("\(a["why"].s)\n\nFall back to \(a["fallback"].s)? You can change this later on the Usage page.")
        }
    }
}

/// Master switch: stops new work, halts running work at its next step and stops background usage probes. ⇧⌘P.
struct MasterPause: View {
    @ObservedObject var store: Store
    var toolbar = false
    var body: some View {
        let paused = store.state["paused_all"].truthy
        Button {
            store.act { try AppState.pauseAll(!paused) }
        } label: {
            Label(paused ? "Resume everything" : "Pause everything", systemImage: paused ? "play.circle.fill" : "pause.circle.fill")
        }
        .modifier(PauseStyle(toolbar: toolbar, paused: paused))
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .help(paused ? "Resume all studio work" : "Stop new work, halt running work after its current step, stop usage probes")
    }
}

private struct PauseStyle: ViewModifier {
    let toolbar: Bool, paused: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if toolbar { content.labelStyle(.titleAndIcon).foregroundStyle(paused ? Theme.warn : Theme.text) } else { content.buttonStyle(Pill(primary: paused)) }
    }
}

/// Says what is real in a demo, and how to go on with an app of one's own.
struct DemoNote: View {
    static let shown = Demo.here
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "theatermasks").foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text("**Demo.** The agents follow a script. The commits, the compiler, the tests and the proof are real. For your own app: `studio doctor` says what is missing, `studio adopt FOLDER NAME` brings it in.")
                .textSelection(.enabled).lineLimit(3)            // no fixedSize here: at no width it is taller than the screen, and the window grows with it
            Spacer(minLength: 0)
        }
        .font(.callout).padding(10)
        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous), tint: Theme.accent.opacity(0.12))
        .padding(.horizontal, 20).padding(.top, 10)
    }
}

/// The answer of the last action, in every window that has actions of its own.
struct NoticeBar: View {
    @EnvironmentObject var store: Store
    @Environment(\.controlActiveState) private var window
    var body: some View {
        VStack(spacing: 0) {
            ForEach(store.held.all) { a in
                HeldAnswer(answer: a).font(.callout)
                    .padding(10).glass(RoundedRectangle(cornerRadius: 14, style: .continuous), tint: Theme.accent.opacity(0.25))
                    .padding(.horizontal, 20).padding(.vertical, 8)
            }
            if !store.message.isEmpty { notice }
        }
            .onChange(of: store.held.all) { old, new in
                if window == .key, new.count > old.count, let a = new.last {
                    AccessibilityNotification.Announcement("\(a.said). Recorded in \(Int(HeldAnswers.seconds)) seconds unless you undo it.").post()
                }
            }
            .onChange(of: store.message) {               // VoiceOver does not notice a line that appears above the page
                if window == .key, !store.message.isEmpty { AccessibilityNotification.Announcement((store.failed ? "Failed: " : "") + store.message).post() }
            }
    }

    private var notice: some View {
        HStack {
            Image(systemName: store.failed ? "exclamationmark.triangle" : "info.circle").foregroundStyle(store.failed ? Theme.bad : Theme.accent)
                .accessibilityLabel(store.failed ? "Failed" : "Done")
            Text(store.message).textSelection(.enabled)
            Spacer()
            Button { store.say("") } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Close this notice")
        }
        .font(.callout).foregroundStyle(Theme.text)
        .padding(10).glass(RoundedRectangle(cornerRadius: 14, style: .continuous), tint: (store.failed ? Theme.bad : Theme.accent).opacity(0.25))
        .padding(.horizontal, 20).padding(.vertical, 8)
    }
}
