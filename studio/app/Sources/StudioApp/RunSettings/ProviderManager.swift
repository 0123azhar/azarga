// Install, sign in to, update and remove the agent command lines.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

/// Provider lifecycle keeps authentication in the provider's own desktop app/CLI and gives agent runs Studio tools over MCP.
struct ProviderManager: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var removing = ""
    @State private var signingOut = ""
    @State private var adding = false
    @State private var newName = ""
    @State private var adapter = "codex"
    @State private var bin = ""
    @State private var cheap = ""
    @State private var standard = ""
    @State private var deep = ""
    @State private var setup: ProviderSetupPlan?
    @State private var managing: ProviderManagePlan?
    @State private var enableAfterSetup = true
    @State private var authentication: [String: JSON] = [:]
    var body: some View {
        let enabled = Set(store.state["models"]["providers"].arr.map { $0["name"].s })
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Model providers").font(.headline); Spacer(); Button("Done") { dismiss() } }
            Text("Studio uses the provider's locally signed-in desktop app or CLI. Passwords and tokens never enter Studio. Each agent run receives only its role-scoped Studio tools over MCP.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Menu {
                ForEach(Providers.catalog.filter { !Providers.allNames().contains($0) }, id: \.self) { provider in
                    Button("Restore \(provider == "codex" ? "ChatGPT / Codex" : provider.capitalized)") {
                        store.act { AppState.change("\(provider) restored") { Config.set("providers.\(provider).deleted", false) } }
                    }
                }
                Button("Custom provider…") { adding = true }
            } label: { Label("Add provider", systemImage: "plus") }.buttonStyle(Pill(primary: true))
            if adding {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Provider name (for example, work-codex)", text: $newName)
                    Picker("Compatible CLI", selection: $adapter) {
                        Text("Codex-compatible").tag("codex"); Text("Claude Code-compatible").tag("claude"); Text("Gemini-compatible").tag("gemini")
                    }
                    TextField("Absolute CLI executable path", text: $bin)
                    TextField("Cheap model", text: $cheap)
                    TextField("Standard model", text: $standard)
                    TextField("Deep model", text: $deep)
                    HStack {
                        Button("Cancel") { adding = false }.buttonStyle(Pill())
                        Button("Add locally") {
                            let n = newName, a = adapter, b = bin, ms = [cheap, standard, deep]
                            store.act { AppState.change("\(n) provider added") { _ = try Models.addProvider(n, adapter: a, bin: b, models: ms) } }
                            adding = false
                        }.buttonStyle(Pill(primary: true))
                            .disabled(newName.isEmpty || bin.isEmpty || [cheap, standard, deep].contains(where: \.isEmpty))
                    }
                    Text("Use a CLI already authenticated by its desktop app or its own login command. The adapter describes its streaming and MCP command format; no secret is requested or copied.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }.textFieldStyle(.roundedBorder).padding(10).background(Theme.raised).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            ForEach(Providers.allNames(), id: \.self) { provider in
                let status = Providers.localStatus(provider)
                let auth = authentication[provider], signedIn = auth?["authenticated"].truthy == true
                HStack {
                    Image(systemName: signedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(signedIn ? .green : .orange)
                    VStack(alignment: .leading) {
                        Text(provider == "codex" ? "ChatGPT / Codex" : provider == "claude" ? "Claude" : provider).fontWeight(.semibold)
                        Text(signedIn ? "Signed in and ready" : auth == nil && status["available"].truthy ? "Checking sign-in…" : status["available"].truthy ? "Installed; sign in required" : "Install and sign in locally first")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle("Use in Studio", isOn: Binding(get: { enabled.contains(provider) }, set: { want in
                        if want && signedIn { onboard(provider) }
                        else if want { managing = ProviderManagePlan(provider) }
                        else { removing = provider }
                    }))
                    .labelsHidden()
                    .disabled(enabled.contains(provider) && enabled.count == 1)
                    Button("Manage…") { managing = ProviderManagePlan(provider) }
                }.padding(10).background(Theme.rail).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Text("The switch controls whether Studio may use a provider. Turning it off keeps the provider's local login and run history. Studio will not disable the last active provider.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(20).frame(width: 500)
        .onAppear { refreshAuthentication() }
        .sheet(item: $setup, onDismiss: { refreshAuthentication() }) { plan in
            ProviderSetup(plan: plan) {
                if enableAfterSetup { onboard(plan.provider, installedByStudio: plan.install) }
                else if plan.install {
                    store.act { AppState.change("\(plan.provider) CLI installed") {
                        Config.set("providers.\(plan.provider).studio_installed_package", Config.get("security.provider_install.providers.\(plan.provider).package"))
                    } }
                }
                setup = nil
            }.environmentObject(store)
        }
        .sheet(item: $managing) { plan in
            ProviderManageSheet(provider: plan.provider, signedIn: authentication[plan.provider]?["authenticated"].truthy == true, active: enabled.contains(plan.provider), canDisable: !enabled.contains(plan.provider) || enabled.count > 1,
                setup: { install, enable in
                    managing = nil
                    enableAfterSetup = enable
                    DispatchQueue.main.async { setup = ProviderSetupPlan(plan.provider, install: install) }
                }, signOut: {
                    managing = nil
                    signingOut = plan.provider
                }).environmentObject(store)
        }
        .confirmationDialog("Disable \(removing.capitalized)?", isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = "" } })) {
            Button("Disable provider") {
                let p = removing; removing = ""
                store.act { AppState.change("\(p) disabled") {
                    try Models.removeProviderAndDisconnect(p)
                } }
            }
            Button("Cancel", role: .cancel) { removing = "" }
        } message: { Text("New work will stop using it and Studio's MCP connection will be removed. The provider app, local sign-in, settings, and run history remain untouched.") }
        .confirmationDialog("Sign out of \(signingOut.capitalized)?", isPresented: Binding(get: { !signingOut.isEmpty }, set: { if !$0 { signingOut = "" } })) {
            Button("Sign out", role: .destructive) {
                let provider = signingOut; signingOut = ""
                store.act({ AppState.change("\(provider) signed out") { try Models.signOutProvider(provider) } }) { result in
                    if result["ok"].truthy { refreshAuthentication() }
                }
            }
            Button("Cancel", role: .cancel) { signingOut = "" }
        } message: { Text("This clears the provider CLI's local session and disables it in Studio. You will need to sign in again before Studio can use it.") }
    }

    /// Enable inference and configure the provider app/CLI as an owner-MCP client in the same action.
    func onboard(_ provider: String, installedByStudio: Bool = false) {
        store.act { AppState.change("\(provider.capitalized) onboarded with Studio MCP") {
            if installedByStudio {
                Config.set("providers.\(provider).studio_installed_package", Config.get("security.provider_install.providers.\(provider).package"))
            }
            _ = try Models.onboardAndConnect(provider)
        } }
    }

    func refreshAuthentication() {
        for provider in Providers.allNames() {
            store.fetch({ Providers.authenticationStatus(provider) }) { authentication[provider] = $0 }
        }
    }
}

private struct ProviderManagePlan: Identifiable {
    let provider: String
    init(_ provider: String) { self.provider = provider }
    var id: String { provider }
}

private struct ProviderManageSheet: View {
    @Environment(\.dismiss) var dismiss
    let provider: String, signedIn: Bool, active: Bool, canDisable: Bool
    let setup: (Bool, Bool) -> Void
    let signOut: () -> Void
    @State private var install = false
    @State private var enable = true

    init(provider: String, signedIn: Bool, active: Bool, canDisable: Bool, setup: @escaping (Bool, Bool) -> Void, signOut: @escaping () -> Void) {
        self.provider = provider; self.signedIn = signedIn; self.active = active; self.canDisable = canDisable; self.setup = setup; self.signOut = signOut
    }

    var studioInstalled: Bool { !Config.get("providers.\(provider).studio_installed_package").s.isEmpty }
    var builtIn: Bool { Providers.catalog.contains(provider) }
    var providerName: String { provider == "codex" ? "ChatGPT / Codex" : provider.capitalized }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Manage \(provider.capitalized)").font(.headline); Spacer(); Button("Done") { dismiss() } }
            GroupBox("Install and sign in") {
                VStack(alignment: .leading, spacing: 10) {
                    Label(signedIn ? "Signed in to \(providerName)" : "Not signed in to \(providerName)",
                          systemImage: signedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(signedIn ? .green : .orange)
                    Toggle("Install the CLI with Studio", isOn: $install).disabled(!builtIn)
                    Toggle("Allow Studio to use \(providerName) after sign-in", isOn: $enable)
                    Text("This only controls Studio's access. You can still use \(providerName) yourself either way. Provider sign-in is completed in its CLI; Studio never reads or stores the credentials.")
                        .font(.caption).foregroundStyle(Theme.muted)
                    if install {
                        HStack { Spacer(); Button("Install selected") { setup(true, enable) }.buttonStyle(Pill(primary: true)) }
                    } else if !signedIn {
                        HStack { Spacer(); Button("Sign in with selected options") { setup(false, enable) }.buttonStyle(Pill(primary: true)) }
                    }
                }.padding(6)
            }
            GroupBox("Studio availability") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(active ? "This provider is enabled. Use the switch on its row to stop Studio using it." : signedIn ? "This provider is signed in but disabled. Use the switch on its row to let Studio use it." : "This provider is disabled. Sign in with the selected options to enable it.")
                        .font(.caption).foregroundStyle(Theme.muted)
                    if signedIn && provider == "gemini" {
                        Text("Sign out of Gemini from its CLI; it has no supported non-interactive sign-out command.")
                            .font(.caption).foregroundStyle(Theme.muted)
                    } else if signedIn {
                        HStack { Spacer(); Button("Sign out of \(providerName)…", role: .destructive, action: signOut).disabled(active && !canDisable) }
                    }
                }.padding(6)
            }
        }.padding(20).frame(width: 520)
    }
}

/// Discloses every local change before launch, then follows the interactive setup to completion.
private struct ProviderSetup: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let plan: ProviderSetupPlan
    let finish: () -> Void
    @State private var started = false
    @State private var terminalOpened = false
    @State private var installFinished = false
    @State private var commandFinished = false
    @State private var signInFinished = false
    @State private var cliFound = false
    @State private var checkingAuth = false
    @State private var downloaded = false
    @State private var verified = false
    @State private var evidence: JSON = [:]
    @State private var evidenceError = ""
    @State private var marker = ""
    let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Set up \(plan.provider.capitalized)").font(.headline); Spacer(); Button("Close") { dismiss() } }
            if !started {
                Text("Review what will happen").font(.title3.weight(.semibold))
                if plan.install {
                    detail("Package", plan.package)
                    if evidence["ok"].truthy {
                        detail("Pinned version", evidence["version"].s)
                        detail("npm executable", evidence["npm"].s)
                        detail("Official registry", evidence["registry"].s)
                        detail("Official source", evidence["repository"].s)
                        detail("Approved publisher", evidence["publisher"].s)
                        detail("Expected SHA-512", evidence["integrity"].s)
                        detail("Registry signatures", "\(evidence["signatures"].int) present; package and dependencies must pass npm audit signatures")
                        detail("Build provenance", evidence["provenance"].truthy ? "Published and available for npm provenance verification" : "Not published by this provider; registry signatures and pinned hash are required")
                    } else if !evidenceError.isEmpty {
                        Text(evidenceError).font(.caption).foregroundStyle(.red)
                        Button("Retry verification") { loadEvidence() }.buttonStyle(Pill())
                    } else { ProgressView("Checking official npm metadata…") }
                    detail("Installed files", plan.packagePath)
                    detail("Command-line executable", plan.executablePath)
                } else {
                    Text("No software will be installed or changed by Studio.").foregroundStyle(Theme.muted)
                }
                detail("Terminal command", plan.command)
                detail("Sign-in data", "Saved by the provider CLI in its own user configuration—not read or stored by Studio")
                if plan.provider == "gemini" {
                    Text("Studio uses Gemini CLI’s manual authentication mode: Terminal shows the sign-in URL instead of relying on automatic browser consent. Google browser approval alone may still not complete individual-account sign-in. If Terminal says its Gemini Code Assist client is no longer supported, choose “Use Gemini API Key” or “Vertex AI” there instead.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("Terminal will remain visible for prompts and consent. npm may request permission if its global directory is protected.")
                    .font(.caption).foregroundStyle(Theme.muted)
                HStack { Spacer(); Button("Cancel") { dismiss() }; Button(plan.install ? "Verify, install and continue" : "Continue to sign in") { start() }.buttonStyle(Pill(primary: true)).disabled(plan.install && !evidence["ok"].truthy) }
            } else {
                Text("Live progress").font(.title3.weight(.semibold))
                step("Reviewed setup details", done: true, active: false)
                step("Opened Terminal", done: terminalOpened, active: !terminalOpened)
                if plan.install {
                    step("Downloaded pinned package with install scripts disabled", done: downloaded, active: terminalOpened && !downloaded)
                    step("Matched approved SHA-512 and verified registry signatures", done: verified, active: downloaded && !verified && !commandFinished)
                }
                if plan.install { step("Installed \(plan.package)", done: installFinished, active: terminalOpened && !installFinished) }
                step("Completed provider sign-in", done: signInFinished, active: terminalOpened && (!plan.install || installFinished) && !commandFinished)
                step("Found \(plan.executablePath)", done: cliFound, active: signInFinished && !cliFound)
                step("Enabled provider and connected Studio tools", done: false, active: signInFinished && cliFound)
                if terminalOpened && !commandFinished { Text("Waiting for the Terminal command to finish…").font(.caption).foregroundStyle(Theme.muted) }
                if signInFinished && cliFound { HStack { Spacer(); Button("Finish onboarding") { finish() }.buttonStyle(Pill(primary: true)) } }
                else if commandFinished && !signInFinished {
                    Text(plan.provider == "gemini"
                         ? "Gemini sign-in did not complete. Studio used manual authentication because Gemini CLI could not obtain browser consent. If Google then rejects its Gemini Code Assist client for individual accounts, retry and choose “Use Gemini API Key” or “Vertex AI” in Terminal."
                         : "Setup did not complete. Review the error in Terminal, then close this window and retry.")
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                else if commandFinished { Text("The command ended, but the CLI is not on Studio's PATH yet. Restart Studio after correcting the npm global PATH.").font(.caption).foregroundStyle(.orange) }
            }
        }
        .padding(20).frame(width: 560)
        .onAppear {
            loadEvidence()
        }
        .onReceive(poll) { _ in
            guard started else { return }
            downloaded = !plan.install || FileManager.default.fileExists(atPath: marker + ".download")
            verified = !plan.install || FileManager.default.fileExists(atPath: marker + ".verified")
            installFinished = !plan.install || FileManager.default.fileExists(atPath: marker + ".install")
            let loginExited = FileManager.default.fileExists(atPath: marker + ".login")
            commandFinished = FileManager.default.fileExists(atPath: marker + ".done")
            let status = Providers.localStatus(plan.provider)
            cliFound = status["available"].truthy
            if loginExited && !signInFinished && !checkingAuth {
                checkingAuth = true
                store.fetch({ Providers.authenticationStatus(plan.provider) }) {
                    signInFinished = $0["authenticated"].truthy
                    checkingAuth = false
                }
            }
        }
    }

    func start() {
        marker = FileManager.default.temporaryDirectory.appendingPathComponent("game-studio-provider-\(UUID().uuidString)").path
        started = true
        terminalOpened = store.setupProvider(plan, evidence: evidence, marker: marker)
    }

    func loadEvidence() {
        guard plan.install else { return }
        evidence = [:]; evidenceError = ""
        store.fetch({ try plan.evidence() }) { result in
            if result["ok"].truthy { evidence = result }
            else { evidenceError = result["error"].s.isEmpty ? "Package verification failed." : result["error"].s }
        }
    }

    @ViewBuilder func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(label).font(.caption.weight(.semibold)); Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
    }

    func step(_ text: String, done: Bool, active: Bool) -> some View {
        Label(text, systemImage: done ? "checkmark.circle.fill" : active ? "circle.dotted" : "circle")
            .foregroundStyle(done ? .green : active ? .primary : Theme.muted)
    }
}
