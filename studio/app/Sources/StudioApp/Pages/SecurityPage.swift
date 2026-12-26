// Privacy and security: the checkup, protected apps, screen access and remote sign-ins.
@_spi(Internal) import SwilChainCore
import AppKit
import Combine
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Editable local trust policy for provider installers. Defaults ship with Studio; overrides live in config.json.
struct SecurityPage: View {
    @EnvironmentObject var store: Store
    @State private var draft = Config.get("security.provider_install")
    @State private var desktopControl = Privacy.desktopEnabled()
    @State private var privacy = Privacy.state()
    @State private var confirmPurge = false
    private let privacyPoll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    @State private var remoteApprovals = Config.get("security.remote.approvals").truthy
    @State private var remoteDiagnostics = Config.get("security.remote.diagnostics").truthy
    @State private var accessibilityGranted = DesktopDrive.accessibilityGranted()
    @State private var screenRecordingGranted = DesktopDrive.screenRecordingGranted()
    @State private var checks: [JSON] = []
    @State private var events: [JSON] = []
    @State private var checking = false
    @State private var confirmDesktop = false
    @State private var confirmSignOut = false
    @State private var showPolicy = false
    @State private var error = ""
    private let providers = ["codex", "claude", "gemini"]

    var body: some View {
        let open = checks.filter { $0["state"].s != "ok" }.count
        let bad = checks.contains { $0["state"].s == "bad" }
        let signedIn = store.state["remote"]["clients"].arr.filter { $0["signed_in"].truthy }.count
        VStack(alignment: .leading, spacing: 16) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: bad ? "exclamationmark.shield.fill" : open > 0 ? "shield.lefthalf.filled" : "checkmark.shield.fill")
                        .font(.system(size: 30)).foregroundStyle(bad ? Theme.bad : open > 0 ? Theme.warn : Theme.good).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(checks.isEmpty ? "Checking…" : bad ? "Action needed" : open > 0 ? "\(open) \(open == 1 ? "setting widens" : "settings widen") access" : "Everything is locked down")
                            .font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                        Text("A checkup of what can reach the studio and what its agents may do.").font(.callout).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if checking { ProgressView().controlSize(.small) }
                    Button("Run full checkup") { runCheckup(full: true) }.buttonStyle(Pill()).disabled(checking)
                        .help("Also recomputes the tamper-evident audit log")
                }
                ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                    Divider().overlay(Theme.line)
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: c["state"].s == "ok" ? "checkmark.circle.fill" : c["state"].s == "bad" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(c["state"].s == "ok" ? Theme.good : c["state"].s == "bad" ? Theme.bad : Theme.warn)
                            .accessibilityLabel(c["state"].s == "ok" ? "OK" : c["state"].s == "bad" ? "Problem" : "Review")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c["title"].s).foregroundStyle(Theme.text)
                            Text(c["detail"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if c["id"].s == "files", c["state"].s == "bad" {
                            Button("Fix") { Security.hardenHome(); runCheckup(full: false) }.buttonStyle(Pill(primary: true))
                        }
                    }
                }
            }

            Card(title: "Remote access", component: "remote") {
                Toggle(isOn: Binding(get: { remoteApprovals }, set: { on in
                    remoteApprovals = on
                    change("security.remote.approvals", on, "Remote approvals \(on ? "allowed" : "turned off")")
                })) {
                    settingLabel("Let remote apps approve releases",
                                 "When off, release, signing and upload approvals can only be given on this Mac. Remote apps can still see status and queue work.")
                }.toggleStyle(.switch).managed("security.remote.approvals")
                Divider().overlay(Theme.line)
                Toggle(isOn: Binding(get: { remoteDiagnostics }, set: { on in
                    remoteDiagnostics = on
                    change("security.remote.diagnostics", on, "Remote database queries and logs \(on ? "allowed" : "turned off")")
                })) {
                    settingLabel("Let remote apps query the database and read logs",
                                 "Read-only SQL on every table and the studio's logs, secrets redacted. When off, remote apps still get the diagnostics triage, traces and diagnoses.")
                }.toggleStyle(.switch).managed("security.remote.diagnostics")
                Divider().overlay(Theme.line)
                HStack {
                    settingLabel(signedIn == 1 ? "1 app is signed in" : "\(signedIn) apps are signed in",
                                 "Signing out removes every remote app's access at once. Each app has to sign in again with a new code.")
                    Spacer()
                    Button("Sign out all apps", role: .destructive) { confirmSignOut = true }.buttonStyle(Pill())
                        .disabled(store.state["remote"]["clients"].arr.isEmpty)
                }
            }
            .confirmationDialog("Sign out every remote app?", isPresented: $confirmSignOut) {
                Button("Sign out all apps", role: .destructive) {
                    store.act({ try Remote.revoke(nil); return ["ok": true, "message": "All remote apps signed out"] }) { _ in runCheckup(full: false) }
                }
            } message: { Text("ChatGPT and other remote apps lose access immediately.") }

            Card(title: "Agent permissions", component: "sandbox") {
                Toggle(isOn: Binding(get: { desktopControl }, set: { on in
                    if on { confirmDesktop = true } else { desktopControl = false; change("security.desktop_control.enabled", false, "Desktop control disabled") }
                })) {
                    settingLabel("Whole-desktop control",
                                 "Off by default. Engineer and QA agents can take screenshots and use the mouse and keyboard across all visible apps. Typed text is redacted from audit logs."
                                 + (privacy["desktop_expires"].optDbl.map { " Turns itself off at \(Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened))." } ?? ""))
                }.toggleStyle(.switch).managed("security.desktop_control.enabled")
                if desktopControl {
                    permission("Accessibility", granted: accessibilityGranted) { _ = DesktopDrive.requestAccessibility(); refreshDesktopPermissions() }
                    permission("Screen Recording", granted: screenRecordingGranted) { _ = DesktopDrive.requestScreenRecording(); refreshDesktopPermissions() }
                }
            }
            .confirmationDialog("Let agents control this Mac?", isPresented: $confirmDesktop) {
                Button("Allow desktop control", role: .destructive) { desktopControl = true; change("security.desktop_control.enabled", true, "Desktop control enabled") }
            } message: { Text("Agents will be able to see everything on screen and click and type in any app, including ones that hold private data. A frame and a Stop button show on every display while they do, protected apps block access while open, and access turns itself off after the time set under Screen privacy.") }

            privacyCard

            Card(title: "Recent security activity") {
                if events.isEmpty { Text("Nothing yet.").foregroundStyle(Theme.muted) }
                ForEach(Array(events.enumerated()), id: \.offset) { _, e in
                    HStack(spacing: 10) {
                        Text(Date(timeIntervalSince1970: e["ts"].dbl).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 130, alignment: .leading)
                        Text(Self.eventName(e["event"].s)).foregroundStyle(e["event"].s.contains("fail") || e["event"].s.contains("reuse") || e["event"].s.contains("blocked") ? Theme.bad : Theme.text)
                        Text(e["detail"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Chip(text: e["actor"].s)
                    }
                }
            }

            Card {
                DisclosureGroup(isExpanded: $showPolicy) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("These values decide exactly which command-line packages Studio trusts. Changes are local to this Mac and take effect on the next verification. A wrong value safely blocks installation.")
                            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        field("Official npm registry", "registry")
                        field("npm executable (blank = auto-detect)", "npm_path")
                        Text("Use an absolute npm path such as /opt/homebrew/bin/npm. The registry must use HTTPS.").font(.caption).foregroundStyle(Theme.muted)
                        ForEach(providers, id: \.self) { provider in
                            Divider().overlay(Theme.line)
                            Text(provider == "codex" ? "ChatGPT / Codex" : provider.capitalized).font(.headline).foregroundStyle(Theme.text)
                            field("Package", "providers.\(provider).package")
                            field("Approved version", "providers.\(provider).version")
                            field("Expected SHA-512", "providers.\(provider).integrity", axis: .vertical)
                            field("Official repository", "providers.\(provider).repository")
                            field("Approved publisher", "providers.\(provider).publisher")
                        }
                        if !error.isEmpty { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.bad) }
                        HStack {
                            Button("Restore audited defaults") { draft = Config.defaults().at("security.provider_install"); error = "" }.buttonStyle(Pill())
                            Spacer()
                            Button("Save install policy") { save() }.buttonStyle(Pill(primary: true))
                        }
                    }.padding(.top, 10)
                } label: {
                    settingLabel("Provider installation policy", "Advanced: the pinned packages, versions and checksums Studio is allowed to install.")
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .onAppear { runCheckup(full: false) }
        .onReceive(privacyPoll) { _ in
            DispatchQueue.global(qos: .utility).async {
                let s = Privacy.state()
                DispatchQueue.main.async { privacy = s; desktopControl = s["desktop"].truthy }
            }
        }
    }

    /// Screen privacy: who is using the screen right now (with Stop), the time box, screenshot retention and protected apps.
    @ViewBuilder var privacyCard: some View {
        let session = privacy["session"], shots = privacy["screenshots"].int
        Card(title: "Screen privacy", component: "security") {
            HStack(spacing: 10) {
                Image(systemName: session.isNull ? "eye.slash" : "eye.fill").foregroundStyle(session.isNull ? Theme.muted : Theme.warn).accessibilityHidden(true)
                settingLabel(session.isNull ? "No agent is using the screen" : "In use now by \(session["who"].s)",
                             session.isNull ? "While an agent views or controls the screen, an orange frame surrounds every display and a banner with a Stop button stays on top. This indicator cannot be turned off, and Control-Option-Command-Period stops access from any app."
                                 : (session["mode"].s == "desktop" ? "Viewing and controlling the whole desktop" : "Testing \(session["project"].s) with the mouse and keyboard")
                                     + " since \(Date(timeIntervalSince1970: session["started"].dbl).formatted(date: .omitted, time: .shortened)).")
                if !session.isNull {
                    Button("Stop", role: .destructive) { privacyAct("Screen access stopped") { try Privacy.stop() } }.buttonStyle(Pill(primary: true))
                        .help("Ends the session, turns whole-desktop control off and pauses app testing for 10 minutes")
                }
            }
            if let until = privacy["stopped_until"].optDbl {
                HStack {
                    Label("You stopped screen access. App testing is paused until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened)).", systemImage: "pause.circle.fill")
                        .foregroundStyle(Theme.warn)
                    Spacer()
                    Button("Resume now") { privacyAct("App testing can use the screen again") { Privacy.resume() } }.buttonStyle(Pill())
                }
            }
            Divider().overlay(Theme.line)
            HStack {
                settingLabel("Turn whole-desktop control off automatically", "Access ends this long after you enable it, so it is never left on by accident.")
                Picker("Turn whole-desktop control off automatically", selection: Binding(get: { privacy["session_minutes"].int }, set: { n in
                    privacyAct("Auto-off updated") { try Privacy.setSessionMinutes(n) }
                })) {
                    Text("After 15 minutes").tag(15); Text("After 1 hour").tag(60); Text("After 8 hours").tag(480); Text("Never").tag(0)
                }.labelsHidden().frame(width: 170)
            }
            Divider().overlay(Theme.line)
            HStack {
                settingLabel("Keep whole-desktop screenshots", "Screenshots of your desktop can show private content. \(shots == 0 ? "None are stored." : "\(shots) stored (\(ByteCountFormatter.string(fromByteCount: Int64(privacy["screenshot_bytes"].int), countStyle: .file))).") Screenshots of the apps you build are kept as test evidence.")
                Picker("Keep whole-desktop screenshots", selection: Binding(get: { privacy["keep_days"].int }, set: { n in
                    privacyAct("Screenshot retention updated") { try Privacy.setKeepDays(n) }
                })) {
                    Text("Delete after use").tag(0); Text("1 day").tag(1); Text("7 days").tag(7); Text("30 days").tag(30)
                }.labelsHidden().frame(width: 170)
                Button("Delete all", role: .destructive) { confirmPurge = true }.buttonStyle(Pill()).disabled(shots == 0)
            }
            Divider().overlay(Theme.line)
            HStack(alignment: .top) {
                settingLabel("Protected apps", "Agents cannot see or control the screen while one of these apps has a window open. Add your bank, mail or messaging apps.")
                Button("Add app…") { addProtectedApp() }.buttonStyle(Pill())
            }
            ForEach(privacy["protected_apps"].strings, id: \.self) { id in
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    Text(Self.appName(id)).foregroundStyle(Theme.text)
                    Text(id).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { privacyAct("\(Self.appName(id)) is no longer protected") { try Privacy.protect(id, false) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Remove \(Self.appName(id)) from protected apps")
                }
            }
        }
        .confirmationDialog("Delete every stored desktop screenshot?", isPresented: $confirmPurge) {
            Button("Delete all", role: .destructive) { privacyAct("Desktop screenshots deleted") { Privacy.purgeScreenshots(all: true) } }
        } message: { Text("This cannot be undone. The audit log keeps the record of what agents did.") }
    }

    static func appName(_ bundleId: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? bundleId.split(separator: ".").last.map(String.init) ?? bundleId
    }

    func privacyAct(_ message: String, _ work: @escaping () throws -> Void) {
        store.act({ try work(); return ["ok": true, "message": J(message)] }) { _ in privacy = Privacy.state(); desktopControl = privacy["desktop"].truthy; runCheckup(full: false) }
    }

    func addProtectedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Protect"
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        privacyAct("Protected apps updated") { for id in ids { try Privacy.protect(id, true) } }
    }

    static func eventName(_ event: String) -> String {
        ["remote.signin": "Remote app signed in", "remote.signin_failed": "Wrong sign-in code", "remote.register": "Remote app registered",
         "remote.revoke": "Remote access revoked", "remote.start": "Remote access started", "remote.stop": "Remote access stopped",
         "remote.refresh_reuse": "Stolen-token check signed an app out", "remote.approval_blocked": "Remote approval blocked",
         "security.change": "Security setting changed", "approval.via_dialog": "Approval answered"][event]
            ?? event.replacingOccurrences(of: ".", with: ": ").replacingOccurrences(of: "_", with: " ")
    }

    func settingLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(Theme.text)
            Text(detail).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    func change(_ key: String, _ on: Bool, _ message: String) {
        store.act({ try Config.set(key, .bool(on)); return ["ok": true, "message": J(message)] }) { _ in runCheckup(full: false) }
    }

    func runCheckup(full: Bool) {
        if full { checking = true }
        DispatchQueue.global(qos: .userInitiated).async {
            let rows = Security.checkup(verifyAudit: full), recent = Security.events()
            DispatchQueue.main.async {
                // Keep the last audit-chain result when a quick refresh skips that check.
                let audit = checks.first { $0["id"].s == "audit" }
                checks = full || audit == nil ? rows : Array(rows.prefix(1)) + [audit!] + rows.dropFirst()
                events = recent
                if full { checking = false }
            }
        }
    }

    @ViewBuilder func field(_ label: String, _ path: String, axis: Axis = .horizontal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            TextField(label, text: binding(path), axis: axis).font(.system(.callout, design: path.contains("integrity") ? .monospaced : .default))
        }
    }

    @ViewBuilder func permission(_ name: String, granted: Bool, request: @escaping () -> Void) -> some View {
        HStack {
            Label("\(name): \(granted ? "Allowed" : "Not allowed in System Settings")", systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Theme.good : Theme.warn)
            Spacer()
            if !granted { Button("Request…", action: request).buttonStyle(Pill()) }
        }
    }

    func refreshDesktopPermissions() {
        accessibilityGranted = DesktopDrive.accessibilityGranted()
        screenRecordingGranted = DesktopDrive.screenRecordingGranted()
    }

    func binding(_ path: String) -> Binding<String> {
        Binding(get: { draft.at(path).s }, set: { value in
            func put(_ node: JSON, _ keys: ArraySlice<Substring>) -> JSON {
                var result: JSON = .object(node.obj); let key = String(keys.first!)
                result[key] = keys.count == 1 ? J(value) : put(node[key], keys.dropFirst())
                return result
            }
            draft = put(draft, path.split(separator: ".")[...])
        })
    }

    func save() {
        var problems: [String] = []
        let registry = draft["registry"].s
        if URL(string: registry)?.scheme != "https" || !registry.hasSuffix("/") { problems.append("Registry must be an HTTPS URL ending in /.") }
        let npm = draft["npm_path"].s
        if !npm.isEmpty && (!npm.hasPrefix("/") || !FileManager.default.isExecutableFile(atPath: npm)) { problems.append("npm path must be an executable absolute path.") }
        for provider in providers {
            let p = draft["providers"][provider]
            if !Rx("^@[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$").test(p["package"].s) { problems.append("\(provider): invalid package name.") }
            if !Rx("^[0-9A-Za-z.+_-]+$").test(p["version"].s) { problems.append("\(provider): invalid version.") }
            if !Rx("^sha512-[A-Za-z0-9+/=]+$").test(p["integrity"].s) { problems.append("\(provider): invalid SHA-512 integrity value.") }
            if p["repository"].s.isEmpty || p["publisher"].s.isEmpty { problems.append("\(provider): repository and publisher are required.") }
        }
        guard problems.isEmpty else { error = problems.joined(separator: " "); return }
        error = ""
        let value = draft
        store.act({ try Config.set("security.provider_install", value); return ["ok": true, "message": "Install policy saved"] }) { _ in runCheckup(full: false) }
    }
}
