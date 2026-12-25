// Installing or signing in to an agent's command line: what will happen first, then each step as it is done.
@_spi(Internal) import SwilChainCore
import Combine
import StudioCore
import SwiftUI

/// Discloses every local change before launch, then follows the interactive setup to completion.
struct ProviderSetup: View {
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
            HStack { Text("Set up \(Connections.title(plan.provider).name)").font(.headline); Spacer(); Button("Close") { dismiss() } }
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
                step("Gets work from the studio", done: false, active: signInFinished && cliFound)
                if terminalOpened && !commandFinished { Text("Waiting for the Terminal command to finish…").font(.caption).foregroundStyle(Theme.muted) }
                if signInFinished && cliFound { HStack { Spacer(); Button("Finish") { finish() }.buttonStyle(Pill(primary: true)) } }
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
