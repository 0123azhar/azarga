// Background database worker and the observable store the views read from. Data and actions come from StudioCore.AppState.
@_spi(Internal) import SwilChainCore
import Combine
import Foundation
import StudioCore

/// One background thread for all database work, so the window never blocks and one SQLite connection is reused.
final class Worker: Thread {
    private let cond = NSCondition()
    private var jobs: [() -> Void] = []

    func run(_ job: @escaping () -> Void) {
        cond.lock()
        jobs.append(job)
        cond.signal()
        cond.unlock()
    }

    override func main() {
        while true {
            cond.lock()
            while jobs.isEmpty { cond.wait() }
            let job = jobs.removeFirst()
            cond.unlock()
            autoreleasepool { job() }   // this thread never exits: without a pool every Pipe/Process a job makes leaks its file handles
        }
    }
}

final class Store: ObservableObject {
    @Published var state: JSON = [:]
    /// One-off notice in the top bar. Success notices clear themselves after 6 s; failures (sticky) stay until closed.
    @Published var message = "" {
        didSet {
            let m = message, keep = sticky
            sticky = false
            guard !m.isEmpty, !keep, !m.hasPrefix("Failed"), !m.hasPrefix("Could not") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if self?.message == m { self?.message = "" } }
        }
    }
    var sticky = false
    @Published var newApp = false
    @Published var vscodeSheet = false
    @Published var loaded = false
    private let worker = Worker()
    private var timer: Timer?

    init() {
        worker.name = "studio-app-db"
        worker.start()
        refresh()
        worker.run { _ = try? Guide.sync() }      // the guide index follows the installed version from the first second
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        refreshDevice()
        deviceTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshDevice() }
        refreshTriage()
        triageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refreshTriage() }
    }

    /// Problems the diagnostics triage finds now (the sidebar badge on Diagnostics): every 5 minutes and whenever that page refreshes.
    @Published var problems = 0
    private var triageTimer: Timer?
    func refreshTriage(_ done: (([JSON]) -> Void)? = nil) {
        worker.run { [weak self] in
            let f = (try? Diag.triage()) ?? []
            let json = f.map(\.json), n = f.filter { $0.level == 0 }.count
            DispatchQueue.main.async { self?.problems = n; done?(json) }
        }
    }

    /// Slow work that never touches this process's database (environment probes, disk sizes, a replay in its own process):
    /// off the database worker, so the window keeps refreshing.
    func background(_ body: @escaping () throws -> JSON, _ done: @escaping (JSON) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r: JSON
            do { r = try body() } catch { r = ["error": J("\(error)")] }
            DispatchQueue.main.async { done(r) }
        }
    }

    /// The top bar's device light. devicectl can take seconds, so it runs off the database worker (DB connections are per thread).
    @Published var device: JSON = [:]
    private var deviceTimer: Timer?, deviceBusy = false
    func refreshDevice() {
        guard !deviceBusy else { return }
        deviceBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let d = Apple.deviceSignal()
            DispatchQueue.main.async { self?.device = d; self?.deviceBusy = false }
        }
    }

    /// Build + run on connected devices takes minutes, so it runs off the database worker like the device light.
    @Published var deviceRunning = false
    func runOnDevices(_ project: String) {
        guard !deviceRunning else { return }
        deviceRunning = true
        message = "Building and running on iPhone/iPad…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r: JSON
            do { r = try Apple.runOnDevices(project) } catch { r = ["ok": false, "message": J("\(error)")] }
            DispatchQueue.main.async { self?.deviceRunning = false; self?.sticky = !r["ok"].truthy; self?.message = r["message"].s }
        }
    }

    func refresh() {
        Quota.autoRefresh()
        worker.run { [weak self] in
            try? AppState.resumeFolders()             // a disk that was connected again
            let s = (try? AppState.state()) ?? ["error": "The studio database could not be read."]
            DispatchQueue.main.async {
                self?.state = s
                self?.loaded = true
            }
        }
    }

    /// Run an action off the main thread, show its one-line result, then reload.
    func act(_ body: @escaping () throws -> JSON, done: ((JSON) -> Void)? = nil) {
        worker.run { [weak self] in
            let r: JSON
            do { r = try body() } catch { r = ["ok": false, "message": J("\(error)")] }
            DispatchQueue.main.async { self?.sticky = !r["ok"].truthy; self?.message = r["message"].s; done?(r) }
            self?.refresh()
        }
    }

    var decisions: [JSON] { state["decisions"].arr }

    /// The bundled `studio` command (inside Game Studio.app), else the installed one.
    static var studioBin: String {
        let inBundle = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/studio").path
        return FileManager.default.isExecutableFile(atPath: inBundle) ? inBundle : "/opt/homebrew/bin/studio"
    }

    /// Start remote access as its own process, so it keeps running while the window is closed.
    func startRemote() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Store.studioBin)
        p.arguments = ["remote", "start"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); message = "Remote access starting…" } catch { message = "Could not start remote access: \(error)" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.refresh() }
    }

    /// Compute something off the main thread and hand the result back on it.
    func fetch(_ body: @escaping () throws -> JSON, _ done: @escaping (JSON) -> Void) {
        worker.run {
            let r: JSON
            do { r = try body() } catch { r = ["error": J("\(error)")] }
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Run a command off the main thread and show its result.
    func shell(_ args: [String], _ okText: String, input: String? = nil) {
        worker.run { [weak self] in
            let r = Sh.run(args, input: input, timeout: 900)
            let why = r.text.components(separatedBy: "\n").first { $0.hasPrefix("FAIL") } ?? String(r.text.suffix(300))
            DispatchQueue.main.async { self?.message = r.code == 0 ? okText : "Failed: \(why)" }
            self?.refresh()
        }
    }

    /// Open the provider's official interactive login in Terminal and leave a marker when it exits.
    func setupProvider(_ plan: ProviderSetupPlan, evidence: JSON, marker: String) -> Bool {
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let pinned = "\(plan.package)@\(evidence["version"].s)"
        let registry = plan.registry
        let npm = evidence["npm"].s
        let npmDir = URL(fileURLWithPath: npm).deletingLastPathComponent().path
        let scriptPath = marker + ".command.zsh"
        let finish = "code=$?; touch \(quote(marker + ".done")); [[ -n ${stage:-} && $stage == /tmp/game-studio-provider.* ]] && rm -rf -- \"$stage\"; rm -f -- \(quote(scriptPath)); exit $code"
        let stage = "export PATH=\(quote(npmDir)):\"$PATH\"; stage=$(mktemp -d /tmp/game-studio-provider.XXXXXX) && cd \"$stage\" && \(quote(npm)) init -y >/dev/null && \(quote(npm)) install --ignore-scripts --registry=\(quote(registry)) \(quote(pinned)) && touch \(quote(marker + ".download")) && test \"$(\(quote(npm)) view --registry=\(quote(registry)) \(quote(pinned)) dist.integrity)\" = \(quote(evidence["integrity"].s)) && \(quote(npm)) audit signatures --registry=\(quote(registry)) && touch \(quote(marker + ".verified"))"
        let command = plan.install
            ? "\(stage) && \(quote(npm)) install -g --registry=\(quote(registry)) \(quote(pinned)) && touch \(quote(marker + ".install")) && \(plan.login) && touch \(quote(marker + ".login"))"
            : "\(plan.login) && touch \(quote(marker + ".login"))"
        do {
            try ("#!/bin/zsh\ntrap \(quote(finish)) EXIT\n\(command)\n").write(toFile: scriptPath, atomically: true, encoding: .utf8)
        } catch {
            message = "Could not prepare \(plan.provider.capitalized) setup: \(error)"
            return false
        }
        let terminalCommand = "/bin/zsh \(quote(scriptPath))"
        let escaped = terminalCommand.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\" to do script \"\(escaped)\"\ntell application \"Terminal\" to activate"
        let r = Sh.run(["osascript", "-e", script], timeout: 15)
        if !r.ok {
            try? FileManager.default.removeItem(atPath: scriptPath)
            message = "Could not open \(plan.provider.capitalized) setup: \(r.err.cut(180))"
        }
        return r.ok
    }
}

struct ProviderSetupPlan: Identifiable {
    let provider: String, package: String, login: String, prefix: String, npm: String
    let install: Bool

    init(_ provider: String, install: Bool) {
        self.provider = provider
        self.install = install
        package = Config.get("security.provider_install.providers.\(provider).package").s
        npm = Self.findNpm()
        let found = npm.isEmpty ? "" : Sh.run([npm, "prefix", "-g"], env: Self.npmEnv(npm), timeout: 5).out.trimmed
        prefix = found.isEmpty ? "(npm will choose its configured global prefix)" : found
        let detected = Config.findBin(provider)
        let installed = prefix.hasPrefix("(") ? provider : "\(prefix)/bin/\(provider)"
        let selected = install ? installed : detected.isEmpty ? provider : detected
        let executable = "'" + selected.replacingOccurrences(of: "'", with: "'\\''") + "'"
        // Gemini CLI asks for this when browser-consent handoff cannot obtain an interactive terminal session.
        login = provider == "gemini" ? "NO_BROWSER=true \(executable)" : provider == "claude" ? "\(executable) auth login" : "\(executable) login"
    }

    var registry: String { Config.get("security.provider_install.registry").s }
    var command: String { (install ? "verify, then npm install -g --registry=\(registry) \(package)@<verified-version> && " : "") + login }
    var id: String { "\(provider)-\(install)" }
    var packagePath: String { prefix.hasPrefix("(") ? prefix : "\(prefix)/lib/node_modules/\(package)" }
    var executablePath: String { prefix.hasPrefix("(") ? prefix : "\(prefix)/bin/\(provider)" }

    static func findNpm() -> String {
        let configured = Config.get("security.provider_install.npm_path").s
        let candidates = [configured.isEmpty ? nil : configured, Sh.which("npm"), "/opt/homebrew/bin/npm", "/usr/local/bin/npm", "/usr/bin/npm"]
        for path in candidates.compactMap({ $0 }) where FileManager.default.isExecutableFile(atPath: path) { return path }
        let shell = Sh.run(["/bin/zsh", "-lic", "command -v npm"], timeout: 5).out.lines.map(\.trimmed)
        return shell.first { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) } ?? ""
    }

    static func npmEnv(_ npm: String) -> [String: String] {
        var result = ProcessInfo.processInfo.environment
        let bin = URL(fileURLWithPath: npm).deletingLastPathComponent().path
        result["PATH"] = bin + ":" + (result["PATH"] ?? "/usr/bin:/bin")
        return result
    }

    /// Versions and hashes reviewed when this Studio release was built. Updating a provider requires a deliberate Studio update.
    var approved: (version: String, integrity: String, repo: String, publisher: String) {
        let p = Config.get("security.provider_install.providers.\(provider)")
        return (p["version"].s, p["integrity"].s, p["repository"].s.lowercased(), p["publisher"].s)
    }

    /// Resolve only official allow-listed packages from npmjs and reject unexpected identity metadata.
    func evidence() throws -> JSON {
        let a = approved
        let npm = Self.findNpm()
        guard !npm.isEmpty else { throw StudioError.value("npm was not found. Install Node.js/npm, then click Retry.") }
        let fields = ["name", "version", "repository.url", "homepage", "_npmUser", "dist.integrity", "dist.tarball",
                      "dist.signatures", "dist.attestations.provenance"]
        let r = Sh.run([npm, "view", "--registry=\(registry)", "\(package)@\(a.version)"] + fields + ["--json"], env: Self.npmEnv(npm), timeout: 30)
        guard r.ok, var j = JSON.parse(r.out) else { throw StudioError.transport("Could not read official npm metadata: \(r.err.cut(180))") }
        let name = j["name"].s, version = j["version"].s, integrity = j["dist.integrity"].s
        let tarball = j["dist.tarball"].s, signatures = j["dist.signatures"].arr
        let repo = firstNonEmpty(j["repository.url"].s, j["homepage"].s).lowercased()
        let publisherRaw = j["_npmUser"].s, publisher = publisherRaw.components(separatedBy: " <").first ?? publisherRaw
        let provenance = !j["dist.attestations.provenance"].isNull
        var mismatches: [String] = []
        if name != package { mismatches.append("package name") }
        if version != a.version { mismatches.append("version") }
        if !sameDigest(integrity, a.integrity) { mismatches.append("SHA-512") }
        if signatures.isEmpty { mismatches.append("registry signature") }
        if !tarball.hasPrefix(registry) { mismatches.append("tarball registry") }
        if !repo.contains(a.repo) { mismatches.append("source repository") }
        if publisher != a.publisher { mismatches.append("publisher") }
        guard mismatches.isEmpty else { throw StudioError.value("Official package check failed: \(mismatches.joined(separator: ", ")).") }
        j = ["ok": true, "name": J(name), "version": J(version), "integrity": J(integrity), "tarball": J(tarball),
             "repository": J(repo), "publisher": J(publisher), "provenance": J(provenance),
             "signatures": J(signatures.count), "registry": J(registry), "npm": J(npm)]
        return j
    }
}
