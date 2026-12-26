// `studio demo`: one feature on its way through the whole studio, without an account, a key or a cost. What the agents say and write is a script. The
// commits, the compiler, the tests, the way back after a fault, the question to the visitor and the proof are what the studio does with every app.
// It has a scratch studio of its own, so that nothing of the owner's is read or changed.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Demo {
    static let name = "demo", app = "tides"
    /// Is this studio the one of a demo?
    public static var here: Bool { JSON.parse(Files.read(Files.join(Config.gsHome(), Scratch.mark)))?["demo"].truthy == true }

    /// How long the script takes for what an agent would think about: 1 is made for people who watch, 0 for tests.
    nonisolated(unsafe) static var pace = 1.0
    /// The app's own check. A test puts something quicker in its place.
    nonisolated(unsafe) static var check = ["swift", "test"]
    /// How many seconds a demo without a terminal waits for the answer in its window.
    nonisolated(unsafe) static var patience = 1800.0
    /// Is there somebody at a terminal who can answer?
    nonisolated(unsafe) static var terminal = { isatty(0) == 1 }
    /// The program as the visitor started it, `.build/debug/studio` perhaps: the commands that the demo names begin with it.
    nonisolated(unsafe) static var called = CommandLine.arguments[0]
    static var me: String { called.contains(" ") ? "'\(called)'" : called }
    /// Goes on as another process in the demo's home; replaced by tests.
    nonisolated(unsafe) static var goOn: (_ home: String, _ args: [String]) throws -> Void = { home, args in
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        setenv("GAME_STUDIO_HOME", home, 1)
        let argv = ([called] + args).map { strdup($0) } + [nil]
        execv(me, argv)
        throw StudioError.runtime("the demo could not start \(me): \(String(cString: strerror(errno)))")
    }
    /// What somebody types while the demo waits; nil: nothing yet, or nobody is there to type.
    nonisolated(unsafe) static var typed: (_ seconds: Double) -> String? = { seconds in
        guard terminal() else { Thread.sleep(forTimeInterval: seconds); return nil }
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, Int32(seconds * 1000)) > 0 ? readLine() ?? "q" : nil                     // the end of the input is a goodbye
    }

    static func command(_ a: CLI.Args, _ o: inout CLI.Out) throws {
        guard !here else { return try play(window: !a.has("no-window"), &o) }
        try canCompile()
        try goOn(try home(), ["demo"] + (a.has("no-window") ? ["--no-window"] : []))
    }

    private static func canCompile() throws {
        guard Sh.run(["swift", "--version"], timeout: 60).ok else {
            throw StudioError.value("the demo compiles and tests a small Swift package, and there is no Swift here. Install Xcode, or: xcode-select --install")
        }
    }

    /// The same for somebody who sits at the window and not at a terminal: another process plays it, in a window of its own.
    public static func launch() throws -> String {
        try canCompile()
        guard !runs(Files.join(Scratch.dir(), name)) else { throw StudioError.value("The demo runs already, in a window of its own.") }
        guard start() else { throw StudioError.runtime("The demo could not be started.") }
        return "The demo opens in a window of its own. The agents in it follow a script, so it needs no account and costs nothing."
    }
    nonisolated(unsafe) static var start: () -> Bool = { Sh.detach([Config.studioBin(), "demo"], env: environment()) }

    /// An empty home. The demo before this one goes: there is nothing in it that anybody made.
    static func home() throws -> String {
        let home = Files.join(Scratch.dir(), name), mark = Files.join(home, Scratch.mark)
        if Files.exists(home) {
            guard JSON.parse(Files.read(mark))?["demo"].truthy == true else { throw StudioError.value("\(home) is there already, and is no demo") }
            guard !runs(home) else { throw StudioError.value("a demo runs already; quit it first (its window, and q where it was started)") }
            try FileManager.default.removeItem(atPath: home)
        }
        try Files.mkdir(Files.join(home, "studio"))
        try Files.write(mark, (["name": J(name), "app": J(app), "copy": false, "demo": true, "at": .double(now())] as JSON).dump(indent: 1))
        return home
    }

    private static func runs(_ home: String) -> Bool {
        let fd = open(Files.join(home, "studio", (Scheduler.lockPath() as NSString).lastPathComponent), O_RDWR)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }

    // MARK: The run

    /// The app with its first commit, and the feature that it is asked for. Returns the work item.
    static func prepare() throws -> Int {
        if let w = try DB.one("SELECT id FROM work WHERE project=? ORDER BY id LIMIT 1", app) { return w["id"].int }
        try Replay.simulate(Config.gsHome())
        try Config.set("proof.device", false)
        try Config.set("qa.max_rounds", 100)                                  // the review looks again, however often the visitor wants other words
        try Replay.freshQuota()
        try DB.kvChange("sim") { sim in                                       // the simulated agent writes no file of its own: the script does
            for p in Providers.names() { for node in ["plan", "build", "debug", "qa"] { sim[p]["data"][node]["files_changed"] = [] } }
        }
        let p = try Projects.new("Tides", platforms: ["macos"], parent: Files.join(Config.gsHome(), "apps"), scaffold: false), dir = p["workdir"].s
        for (file, text) in DemoScript.start { try Files.write(Files.join(dir, file), text) }
        try Git.check(dir, "add", "-A")
        try Git.check(dir, "-c", "user.name=studio", "-c", "user.email=studio@localhost", "commit", "-q", "-m", "feat: harbours and their tides")
        let policy = Layout(dir, at: "HEAD", slug: app).policy.merging(["checks": [["name": "tests", "cmd": J(check), "timeout": 600]]]) { $1 }          // as an app that is adopted
        try DB.x("UPDATE projects SET policy=? WHERE slug=?", JSON.object(policy).dump(), app)
        return try Projects.enqueue(app, "feature", "Show the next tide", payload: [
            "instructions": "One line for the top of the screen that says when the next high or low water comes.",
            "acceptance": J(DemoScript.goals), "plan": true, "platform": "macos",
        ])
    }

    static func play(window: Bool, _ o: inout CLI.Out) throws {
        let id = try prepare(), s = Scheduler(), say = Workbench.say
        try s.lock()
        defer { s.waitAll(); s.unlock() }
        try s.recover()
        say("The studio builds a feature for a small app, “Tides”: \(DemoScript.goals.count) goals, and none counts as reached before it is proven.")
        say("The agents follow a script, so this needs no account and costs nothing. The commits, the compiler, the tests and the proof are real.")
        let seen = window && shows(), here = terminal()
        if window { say(seen ? "The window shows the same, live." : "There is no window here (with Xcode, swift build --product StudioApp makes it): the story follows in this terminal.") }
        say("")
        var told = 0, asked = 0.0
        while true {
            try s.tick()
            let w = try DB.work(id) ?? [:], story = try lines(Track.plan(id).at(now()).rounds)
            for l in story.dropFirst(told) { say(l) }
            told = max(told, story.count)
            switch w["state"].s {
            case "done":
                s.waitAll()
                return o.set(true, "all \(DemoScript.goals.count) goals are proven, each by something that the studio recorded itself", try end(id))
            case "failed", "cancelled": return o.set(false, "the demo ended early: \(w["state"].s) \(w["blocker"].s.cut(300))")
            case "blocked":
                guard let pend = try Workflow.ownerPending(id) else { return o.set(false, "the demo stopped: \(w["blocker"].s.cut(400))") }
                if asked != w["updated"].dbl {
                    asked = w["updated"].dbl
                    say("  You      “\(pend["checks"][0].s)” \(pend["notes"][0].s)")
                    guard seen || here else {
                        return o.set(true, "\(DemoScript.goals.count - 1) of \(DemoScript.goals.count) goals are proven. The last one needs a person: run \(me) demo in a terminal to answer")
                    }
                    say("           " + (seen ? "Answer in the window" + (here ? ", or here: " : ".") : "Your answer: ") + (here ? "y (yes), n (no), q (quit)" : ""))
                }
                // With nobody at a terminal the answer comes in the window, which goes on by itself; this process does not wait for it for ever.
                if !here, now() - asked > patience { return o.set(true, "the demo waits for your answer in its window") }
                guard let key = typed(0.5)?.trimmed.lowercased() else { continue }
                if key.hasPrefix("q") { return o.set(true, "the demo waits for your answer; \(me) demo begins anew", ["delete it:  \(me) scratch remove \(name)"]) }
                guard let yes = key.hasPrefix("y") ? true : key.hasPrefix("n") ? false : nil else { continue }
                if !yes { say("           What is wrong with it?") }
                let why = yes ? "" : line()
                do { try Workflow.ownerVerification(id, passed: yes, note: why, actor: NSUserName()) } catch { say("           \(error)") }      // answered in the window meanwhile
            default: Thread.sleep(forTimeInterval: 0.3)
            }
        }
    }

    /// The next line that somebody types, within five minutes.
    private static func line() -> String {
        for _ in 0..<600 { if let text = typed(0.5) { return text } }
        return ""
    }

    /// Shows the app's page of this home. false: there is no window program.
    nonisolated(unsafe) static var shows: () -> Bool = {
        Files.exists(Workbench.windowProgram()) && Sh.detach([Workbench.windowProgram()], env: ProcessInfo.processInfo.environment.merging(["STUDIO_PAGE": "app/\(app)"]) { $1 })
    }

    /// What has happened so far, a line for each station that is through: only what the studio recorded, as in the window.
    static func lines(_ rounds: [Track.Round]) -> [String] {
        rounds.flatMap { r in
            r.cells.filter { $0.to != nil && ![.works, .waits].contains($0.state) }.compactMap { c -> String? in
                let tests = c.passed.map { "\($0) tests pass" + (c.failed > 0 ? ", \(c.failed) \(c.failed == 1 ? "fails" : "fail")" : "") } ?? ""
                let text: String
                switch c.station {
                case .test: text = c.state != .bad || c.why.isEmpty ? firstNonEmpty(tests, "checked") : c.why + (c.passed.map { $0 > 0 ? " (\($0) pass)" : "" } ?? "")
                case .review: text = c.state == .bad ? c.why : c.told
                case .you: text = c.state != .bad ? "you say that it is so" : Rx("\\(owner: (.*)\\)$", dotAll: true).first(c.why).map { "you say: “\($0[1])”" } ?? "you say that it is not so"
                case .proof: text = c.goals.isEmpty ? c.told : "\(c.goals.filter { $0 }.count) of \(c.goals.count) goals are proven"
                default: text = c.told
                }
                return "  \(c.station.name.padding(toLength: 7, withPad: " ", startingAt: 0)) \(c.state == .bad ? "✗" : "✓") \(text.cut(200))"
            }
        }
    }

    /// Where the proof of each goal is, and what comes next.
    private static func end(_ id: Int) throws -> [String] {
        let report = try Proof.report(id), dir = try DB.project(app)?["workdir"].s ?? ""
        return report["items"].arr.flatMap { item -> [String] in
            let proof = item["proof"].obj, own = proof["owner"].map { "your own answer, " + (Rx("#\\d+").first($0.s)?[0] ?? "on record") }
            return ["✓ " + item["criterion"].s, "    " + (own ?? proof.sorted { $0.key < $1.key }.map(\.value.s).joined(separator: "; ")).replacingOccurrences(of: ", 0 failed, 0 skipped", with: "").cut(170)]
        }
            + ["", "the code and its commits:  git -C '\(dir)' log --stat", "what your own app needs:   \(me) doctor",
               "bring your own app in:     \(me) adopt FOLDER NAME", "delete this demo:          \(me) scratch remove \(name)"]
    }
}
