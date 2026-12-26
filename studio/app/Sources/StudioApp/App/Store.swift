// The observable store the views read from. Data and actions come from StudioCore.AppState, on one background thread (DatabaseWorker);
// housekeeping has another.
@_spi(Internal) import SwilChainCore
import Combine
import Foundation
import StudioCore

final class Store: ObservableObject {
    @Published var state: JSON = [:]
    /// One-off notice in the top bar. The one of a success goes after 6 s; that of a failure stays until it is closed.
    @Published private(set) var message = ""
    @Published private(set) var failed = false

    func say(_ text: String, failed bad: Bool = false) {
        message = text; failed = bad
        guard !text.isEmpty, !bad else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if let self, message == text, !failed { message = "" } }
    }

    /// The answer of an action.
    func say(_ r: JSON) { say(firstNonEmpty(r["message"].s, r["error"].s), failed: !r["ok"].truthy) }

    /// Actions at work, by key. The buttons of such an action stay off until the state after it is on screen: a second click would queue
    /// the same work twice, or answer a question that is no longer asked.
    @Published private(set) var busy: Set<String> = []
    @Published var newApp = false
    @Published var vscodeSheet = false
    /// The row that is open on the Connections page, as `kind:id`.
    @Published var connection = ""
    /// The install or sign-in that the owner is asked about.
    @Published var providerSetup: ProviderSetupPlan?
    @Published var loaded = false
    /// How many answers of `fetch`, `background` and `refreshTriage` are still to come: a picture of a page waits for them.
    private(set) var fetching = 0
    private let worker = DatabaseWorker(), keeper = DatabaseWorker(), watch = StateWatch()
    /// One after another, so that two changes of a setting end in the order they were made.
    private let commands = DispatchQueue(label: "studio-app-commands", qos: .userInitiated)
    private var timer: Timer?

    /// The tab that Diagnostics shows (its id), so that another page can open one and coming back finds the same.
    @Published var diagnosticsTab = ""

    /// `quiet`: for a picture of a page. It reads once and does none of the window's chores.
    private let quiet: Bool
    init(quiet: Bool = false) {
        self.quiet = quiet
        worker.name = "studio-app-db"
        worker.start()
        guard !quiet else { refresh(); return }
        keeper.name = "studio-app-housekeeping"
        keeper.start()
        refresh()
        worker.run { try? Updates.note() }
        worker.run { _ = try? Guide.sync() }      // the guide index follows the installed version from the first second
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh(byTimer: true) }
        refreshDevice()
        deviceTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshDevice() }
        refreshTriage()
        housekeeping()
        triageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refreshTriage(); self?.housekeeping() }
    }

    /// Off the worker of the window: a push to the phone can wait for the network.
    private func housekeeping() {
        keeper.run("housekeeping") {
            if !Scheduler.isRunning() { try? Scheduler.housekeeping() }
            if !DemoNote.shown { Connections.lookAtAgents(after: 3600) }     // Home says when an agent was signed out
        }
    }

    /// Ask the agents' command lines who is signed in, unless they were asked a moment ago.
    func lookAtAgents(after age: Double = 600) {
        guard !quiet, !DemoNote.shown else { return }
        keeper.run("agents") { [weak self] in if !Connections.lookAtAgents(after: age).obj.isEmpty { self?.refresh() } }
    }

    /// Prove a connection, or all in use (""), by using it. It can take half a minute, and the window goes on meanwhile.
    func check(_ id: String = "", _ action: String = "check") {
        let key = "check-\(id)"
        guard busy.insert(key).inserted else { return }
        keeper.run { [weak self] in
            let r: JSON
            do {
                let a = try Connections.act(action, id)
                r = ["ok": .bool(a.ok), "message": J(([a.head] + (id.isEmpty ? [] : a.rows)).joined(separator: ". "))]
            } catch { r = ["ok": false, "message": J("\(error)")] }
            DispatchQueue.main.async { self?.say(r) }
            self?.refresh(shown: { _ = self?.busy.remove(key) })
        }
    }

    /// Show what installing or signing in to an agent's command line will do. Finding npm takes a moment.
    func setUp(_ provider: String, install: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plan = ProviderSetupPlan(provider, install: install)
            DispatchQueue.main.async { self?.providerSetup = plan }
        }
    }

    /// Problems the diagnostics triage finds now (the sidebar badge on Diagnostics): every 5 minutes and whenever that page refreshes.
    @Published var problems = 0
    private var triageTimer: Timer?
    func refreshTriage(_ done: (([JSON]) -> Void)? = nil) {
        if done != nil { fetching += 1 }
        worker.run(done == nil ? "triage" : "") { [weak self] in
            let f = (try? Diag.triage()) ?? []
            let json = f.map(\.json), n = f.filter { $0.level == 0 }.count
            DispatchQueue.main.async {
                self?.problems = n
                if let done { done(json); self?.fetching -= 1 }
            }
        }
    }

    /// Slow work that never touches this process's database (environment probes, disk sizes, a replay in its own process):
    /// off the database worker, so the window keeps refreshing.
    func background(_ body: @escaping () throws -> JSON, _ done: @escaping (JSON) -> Void) {
        fetching += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let r: JSON
            do { r = try body() } catch { r = ["error": J("\(error)")] }
            DispatchQueue.main.async { done(r); self.fetching -= 1 }
        }
    }

    /// The top bar's device light. devicectl can take seconds, so it runs off the database worker (DB connections are per thread).
    @Published var device: JSON = [:]
    private var deviceTimer: Timer?, deviceBusy = false
    func refreshDevice() {
        guard !deviceBusy, !DemoNote.shown else { return }                  // a demo has nothing to do with the owner's iPhone or accounts
        deviceBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let d = Apple.deviceSignal()
            DispatchQueue.main.async { self?.device = d; self?.deviceBusy = false }
        }
    }

    /// Building and running on the connected devices takes minutes, so it runs off the database worker like the device light.
    @Published var deviceRunning = false
    func runOnDevices(_ project: String) {
        guard !deviceRunning else { return }
        deviceRunning = true
        say("Building and running on iPhone/iPad…")
        background({ try Apple.runOnDevices(project) }) { [weak self] r in self?.deviceRunning = false; self?.say(r) }
    }

    /// The apps that are being rebuilt. That takes minutes as well, and every other button has to work meanwhile, "Pause everything" first of all.
    @Published private(set) var rebuilding: Set<String> = []
    func rebuild(_ slug: String) {
        guard rebuilding.insert(slug).inserted else { return }
        background({ try Projects.rebuildRelaunch(slug) }) { [weak self] r in
            self?.rebuilding.remove(slug)
            self?.say(r)
            self?.refresh()
            if r["relaunch_studio"].truthy {
                Task { @MainActor in
                    while self?.answering == true { try? await Task.sleep(for: .milliseconds(200)) }      // the restart would lose the answer
                    relaunchStudio()
                    self?.say(["ok": true, "message": "Rebuilt Azarga. This window is still the earlier version: quit it and open it again when you are ready."])
                }
            }
        }
    }

    /// The question that the Studio agent is working on, and the last one that it could not answer. They are not in its page: leaving the page
    /// would lose the request, and a second one could run beside it.
    @Published private(set) var agentAsked = ""
    /// A question that another page hands over: it is put into the field of the Studio agent, and sent by whoever reads it there.
    var agentDraft: String?
    /// The part of the plans that the owner is setting ("seven_day": 12), until it is saved and shown. It is here and not in the view, because the
    /// view can close within the moment that several clicks have to become one change, and because every plan shows the same setting.
    @Published private(set) var keeping: [String: Double] = [:]
    private var keepers: [String: DispatchWorkItem] = [:]
    func keep(_ win: String, _ pct: Double, reload: @escaping (@escaping () -> Void) -> Void) {
        guard let key = Quota.reserveKey(win) else { return }
        keeping[key] = pct
        keepers[key]?.cancel()
        let save = DispatchWorkItem { [weak self] in
            self?.act({
                let n = try Quota.setReserve(key, pct)
                if n > 0 { _ = try AppState.start() }
                return ["ok": true, "message": J("\(Int(pct))% is kept for you now." + (n > 0 ? " \(n) waiting item\(n == 1 ? " looks" : "s look") for room again." : ""))]
            }) { _ in reload { if self?.keeping[key] == pct { self?.keeping[key] = nil } } }
        }
        keepers[key] = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: save)
    }
    /// What a page opens with: the question of the Guide, or on the Usage page the plan or the app that is open (`studio page guide/QUESTION`).
    var opensWith = ""
    @Published private(set) var agentFailed: (question: String, why: String)?
    private var agentRequest: Sh.CancellationToken?

    /// Runs as a `studio` process of its own, which ends by itself; the database worker never waits on a model.
    func askAgent(_ question: String) {
        guard agentRequest == nil else { return }
        let request = Sh.CancellationToken()
        agentRequest = request; agentAsked = question; agentFailed = nil
        background({
            let r = Sh.run([Store.studioBin, "agent", "ask", question], timeout: StudioAgent.longest, cancellation: request)
            return ["error": J(r.code == 0 ? "" : CLI.reason(r.text))]
        }) { [weak self] r in
            guard let self, agentRequest === request else { return }
            agentRequest = nil; agentAsked = ""
            if !r["error"].s.isEmpty { agentFailed = (question, "Could not answer: \(r["error"].s)") }
            refresh()
        }
    }

    func stopAgent() { agentRequest?.cancel(); agentRequest = nil; agentAsked = "" }
    func forgetAgentFailure() { agentFailed = nil }

    private var editors: [String: FileEditor] = [:]
    /// The Files tab of the app in the folder `root`: one for all its work items, and still there when the window is opened again.
    func editor(_ root: String) -> FileEditor {
        if let e = editors[root] { return e }
        let e = FileEditor(root)
        editors[root] = e
        return e
    }
    var unsavedEdits: [FileEditor] { editors.values.filter { $0.file.unsaved }.sorted { $0.file.root < $1.file.root } }

    /// Show the state as it is now. A round of the timer reads it only when there can be news. `shown` runs once it is on screen.
    func refresh(byTimer: Bool = false, shown: (() -> Void)? = nil) {
        worker.run(byTimer ? "timer" : shown == nil ? "refresh" : "") { [weak self, quiet] in
            if !quiet { Quota.autoRefresh(); Factory.autoRound(); AppUpdate.autoCheck() }       // these look into the database whether it is time
            if byTimer, self?.watch.due() != true { return }
            if !quiet { try? AppState.resumeFolders() }                  // a disk that was connected again
            do {
                let s = try AppState.state()
                DispatchQueue.main.async { self?.state = s; self?.loaded = true; self?.refreshCrew(); shown?() }
            } catch {
                self?.watch.failed()                  // the last known state stays: an empty one would say that nothing needs the owner
                DispatchQueue.main.async {
                    self?.state["error"] = J("The studio database could not be read, so this may be out of date: \(error)")
                    self?.loaded = true
                    shown?()
                }
            }
        }
    }

    /// Run an action off the main thread, show its one-line result, then reload. With a `key` it is not started again before that (see `busy`).
    func act(key: String? = nil, _ body: @escaping () throws -> JSON, done: ((JSON) -> Void)? = nil) {
        if let key { guard busy.insert(key).inserted else { return } }
        worker.run { [weak self] in
            let r: JSON
            do { r = try body() } catch { r = ["ok": false, "message": J("\(error)")] }
            DispatchQueue.main.async { self?.say(r); done?(r) }
            self?.refresh(shown: key.map { key in { _ = self?.busy.remove(key) } })
        }
    }

    /// Answers to the studio's questions that can still be taken back.
    @Published private(set) var held = HeldAnswers()

    /// Answer a question. What goes on record waits a moment first, so that a wrong click can be undone.
    func answer(_ q: Question, _ choice: String, done: ((JSON) -> Void)? = nil) {
        let key = "decide-\(q.key)"
        guard HeldAnswers.holds(choice) else { return act(key: key, { try AppState.act(q.work, choice, asked: q.key) }, done: done) }
        guard !busy.contains(key), let a = held.hold(q.key, of: q.work, choice) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + HeldAnswers.seconds) { [weak self] in
            guard let self, held.take(a) else { return }
            act(key: key, { try AppState.act(q.work, choice, asked: q.key) }, done: done)
        }
    }

    func undo(_ a: HeldAnswers.Answer) {
        if held.undo(a) { say("Taken back. Nothing was recorded, and #\(a.work) still waits for your answer.") }
    }

    /// Whether an answer is not on record yet, held or just being written.
    private var answering: Bool { !held.all.isEmpty || busy.contains { $0.hasPrefix("decide-") } }

    var decisions: [JSON] { state["decisions"].arr }

    /// False while the database cannot be read. An empty list then says nothing, and must not look like "there is none".
    var known: Bool { state["error"].s.isEmpty }
    static let unknown = "Not known while the studio database cannot be read."

    /// The bundled `studio` command (inside Azarga.app), else the installed one.
    static var studioBin: String {
        let inBundle = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/studio").path
        return FileManager.default.isExecutableFile(atPath: inBundle) ? inBundle : "/opt/homebrew/bin/studio"
    }

    /// Start remote access as its own process, so it keeps running while the window is closed. Why it ends is in its state (Remote.status).
    func startRemote() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Store.studioBin)
        p.arguments = ["remote", "start"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
        do { try p.run(); say("Remote access starting…") } catch { say("Could not start remote access: \(error)", failed: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.refresh() }
    }

    /// The moment that a picture of an app's work shows (0…1); nil: how it stands.
    var trackPlace: Double?
    /// Whether nothing on a page may move: a picture is taken of it.
    var still: Bool { quiet }

    /// An older work item that the owner chose to watch again, for each app.
    @Published var watched: [String: Int] = [:]

    /// The work to watch in an app, when there is news since `mark`; else nil.
    @MainActor func track(_ slug: String, since mark: String) async -> (plan: Track.Plan, mark: String)? {
        let chosen = watched[slug]
        return await track(since: mark) { chosen ?? (try? Track.work(slug)).flatMap { $0 } }
    }
    /// The same for one work item.
    @MainActor func track(work id: Int, since mark: String) async -> (plan: Track.Plan, mark: String)? { await track(since: mark) { id } }

    @MainActor private func track(since mark: String, _ which: @escaping @Sendable () -> Int?) async -> (plan: Track.Plan, mark: String)? {
        fetching += 1
        defer { fetching -= 1 }
        return await withCheckedContinuation { c in
            worker.run {
                let new = which().flatMap { id -> (Track.Plan, String)? in
                    let now = Track.mark(id)
                    return now == mark ? nil : (try? Track.plan(id)).map { ($0, now) }
                }
                c.resume(returning: new.map { (plan: $0.0, mark: $0.1) })
            }
        }
    }

    /// The crew, what runs and what the limits meant, for the place that the page is about (Roster.report).
    @Published private(set) var crew: JSON = [:]
    /// What was read for the place before goes at once: it would stand under the name of the new one. Limits and plans are the same everywhere.
    var crewScope = Scope() {
        didSet {
            guard crewScope != oldValue else { return }
            crew = ["marks": crew["marks"], "room": crew["room"]]
            refreshCrew()
        }
    }
    /// Whether the Specialists page or the panel is on screen: nobody else needs the crew.
    var crewShown = false { didSet { if crewShown, !oldValue { refreshCrew() } } }
    private var crewAsked = false, crewAgain = false
    /// The specialist whose details are open.
    @Published var specialist = ""
    /// The specialist to scroll to, once its page is there.
    @Published var reveal: String?
    /// One at a time, and once more when it was asked for meanwhile: reports that pile up would stand in front of the next click.
    func refreshCrew() {
        guard crewShown else { return }
        guard !crewAsked else { crewAgain = true; return }
        crewAsked = true
        let at = crewScope
        fetch({ try Roster.report(app: at.app, os: at.os) }) { [weak self] r in
            guard let self else { return }
            crewAsked = false
            if at == crewScope { if r["error"].isNull { crew = r } else { crew["error"] = r["error"] } }      // else an answer for the page before this one
            if crewAgain { crewAgain = false; refreshCrew() }
        }
    }
    /// Sets a specialist's provider, model and effort for one place; all empty: it inherits again.
    func pin(_ name: String, _ label: String, _ p: String, _ mo: String, _ e: String, _ sc: Scope) {
        let what = p.isEmpty && mo.isEmpty && e.isEmpty ? "reset" : "set to " + [p, mo, e.isEmpty ? "" : "\(e) effort"].filter { !$0.isEmpty }.joined(separator: " ")
        act { AppState.change("\(label) \(what)") { try Models.setSpecialist(name, provider: p, model: mo, effort: e, app: sc.app, os: sc.os) } }
    }

    /// Compute something off the main thread and hand the result back on it.
    func fetch(_ body: @escaping () throws -> JSON, _ done: @escaping (JSON) -> Void) {
        fetching += 1
        worker.run {
            let r: JSON
            do { r = try body() } catch { r = ["error": J("\(error)")] }
            DispatchQueue.main.async { done(r); self.fetching -= 1 }
        }
    }

    /// Run a command and show its result. It may take minutes (an install), so it runs off the database worker.
    func shell(_ args: [String], _ okText: String, input: String? = nil) {
        commands.async { [weak self] in
            let r = Sh.run(args, input: input, timeout: 900)
            DispatchQueue.main.async {
                self?.say(r.code == 0 ? okText : CLI.reason(r.text), failed: r.code != 0)
                self?.refresh()
            }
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
            say("Could not prepare \(plan.provider.capitalized) setup: \(error)", failed: true)
            return false
        }
        let terminalCommand = "/bin/zsh \(quote(scriptPath))"
        let escaped = terminalCommand.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\" to do script \"\(escaped)\"\ntell application \"Terminal\" to activate"
        let r = Sh.run(["osascript", "-e", script], timeout: 15)
        if !r.ok {
            try? FileManager.default.removeItem(atPath: scriptPath)
            say("Could not open \(plan.provider.capitalized) setup: \(r.err.cut(180))", failed: true)
        }
        return r.ok
    }
}

/// The Files tab's open file, for the views that show it.
final class FileEditor: ObservableObject {
    @Published var file: OpenFile
    init(_ root: String) { file = OpenFile(root) }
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
        let adapter = Providers.adapter(provider)                          // an agent that the owner added signs in as the one it works like
        login = adapter == "gemini" ? "NO_BROWSER=true \(executable)" : adapter == "claude" ? "\(executable) auth login" : "\(executable) login"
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
