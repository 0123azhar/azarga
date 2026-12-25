// Shared test base: temporary GAME_STUDIO_HOME, both providers simulated. No real provider calls.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainEmbed
@_spi(Internal) import SwilChainA2A
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainStore

class Base: XCTestCase {
    var tmp = ""
    var temporaryParent: String { NSTemporaryDirectory() }
    static let R = Model("R", [Field("summary", .str)])

    override func setUpWithError() throws {
        tmp = Files.join(temporaryParent, "studio-test-\(randomHex(6))")
        try Files.mkdir(tmp)
        tmp = Files.resolve(tmp)
        addTeardownBlock { [tmp] in try FileManager.default.removeItem(atPath: tmp) }
        let gitEnv = ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": Files.join(tmp, "gitconfig"),
                      "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"]
        try Files.write(Files.join(tmp, "gitconfig"), "[init]\n    defaultBranch = main\n")
        for (key, value) in gitEnv {
            let previous = env(key)
            addTeardownBlock {
                if let previous { setenv(key, previous, 1) } else { unsetenv(key) }
            }
            setenv(key, value, 1)
        }
        addTeardownBlock { [tmp] in Base.offline(home: tmp) }
        Base.offline(home: tmp)
        for p in ["claude", "codex"] { try Config.set("providers.\(p).sim", true) }
    }

    /// Nothing outside the tests answers: no Xcode, GitHub, VS Code, Keychain, auth.json or network, and the studio's data is below `home`. It also
    /// holds after the test, because a thread can outlive it.
    private static func offline(home: String) {
        setenv("GAME_STUDIO_HOME", Files.join(home, "gshome"), 1)
        Config.userStudioHome = Files.join(home, "user-home", ".game-studio")      // never the owner's real toolkit pointer
        Connections.home = Files.join(home, "user-home")                           // nor the settings of the owner's apps
        XcodeBridge.transport = { _ in ["result": ["tools": []]] }
        XcodeBridge.shared.reset()
        GitHubBridge.transport = { _ in ["result": ["tools": []]] }
        GitHubBridge.shared.reset()
        VSCodeBridge.transport = nil
        Projects.gh = { args, _ in ShResult(code: 1, out: "", err: "no GitHub in tests: gh \(args.joined(separator: " "))") }
        Setup.ghSignedIn = { false }
        DirectUsage.keychain = { _ in ("not found", nil, "test") }
        TrialSimulator.ctl = { _ in ShResult(code: 1, out: "", err: "no simctl in tests") }
        Setup.simulator = { ["state": "ready", "devices": []] }         // no simctl in tests
        DirectUsage.codexFile = { nil }
        DirectUsage.http = { url, _ in throw StudioError.transport("no network in tests: \(url)") }
    }

    @discardableResult
    func project(_ slug: String = "demo", kind: String = "app", workdir: String = "") throws -> Int {
        try DB.x("INSERT INTO projects(slug,name,repo,kind,platforms,bundle_id,workdir,created) VALUES(?,?,?,?,?,?,?,?)",
                 slug, slug.capitalized, workdir, kind, "[\"ios\"]", "com.example.\(slug)", workdir, now())
        return try DB.x("INSERT INTO work(project,kind,title,created,updated) VALUES(?,?,?,?,?)", slug, "feature", "t", now(), now()).lastRowId
    }

    /// Xcode, GitHub and VS Code each serve one tool that the owner may use. Gives what they were asked, as "GitHub tools/list".
    func outsideServers() throws -> Locked<[String]> {
        let asked = Locked<[String]>([])
        func server(_ name: String, _ tool: String) -> @Sendable (JSON) throws -> JSON {
            { m in
                asked.withValue { $0.append("\(name) \(m["method"].s)") }
                guard m["method"].s == "tools/list" else { return ["result": ["content": [["type": "text", "text": J("ran \(m["params"]["name"].s)")]]]] }
                return ["result": ["tools": [["name": J(tool), "description": "d", "inputSchema": ["type": "object", "properties": [:]]]]]]
            }
        }
        XcodeBridge.transport = server("Xcode", "DocumentationSearch")
        GitHubBridge.transport = server("GitHub", "list_issues")
        VSCodeBridge.transport = server("VS Code", "hover")
        for s in [XcodeBridge.shared, GitHubBridge.shared] { s.reset() }
        try Files.write(Files.join(VSCodeBridge.dir(), "1.json"), "{\"pid\": 1, \"socket\": \"\(Files.join(tmp, "none.sock"))\", \"folders\": []}")
        return asked
    }

    /// Every write of one stored value fails from now on, as with a full disk; reads still work.
    func refuseWrites(to key: String) throws {
        for event in ["INSERT", "UPDATE"] {
            try DB.x("CREATE TRIGGER refuse_\(event) BEFORE \(event) ON kv WHEN NEW.key='\(key)' BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END")
        }
    }

    func allowWrites() throws { for event in ["INSERT", "UPDATE"] { try DB.x("DROP TRIGGER refuse_\(event)") } }

    func fresh(_ pool: String, _ used: Double, resetsIn: Double = 3600) throws {
        try Quota.record(pool, "five_hour", used, now() + resetsIn, "provider-reported", "test")
    }

    func checkedGit(_ cwd: String, _ a: String...) { let r = Sh.run(["git", "-C", cwd, "-c", "user.name=t", "-c", "user.email=t@t"] + a); XCTAssertTrue(r.ok, r.text) }

    func gitRepo(_ name: String = "repo") throws -> String {
        let repo = Files.join(tmp, name)
        try Files.mkdir(repo)
        for a in [["init", "-q"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init"]] {
            let r = Sh.run(["git", "-C", repo] + a)
            XCTAssertTrue(r.ok, r.text)
        }
        return repo
    }
}

/// A value that a test's @Sendable closures (fetchers, transports, nodes, callbacks) update and the test reads afterwards.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withValue(_ edit: (inout T) -> Void) { lock.withLock { edit(&value) } }
    var v: T {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// For immediate A2A replies, signal the test after the production store commits a terminal state.
final class ObservedTaskStore: A2ATaskStore, @unchecked Sendable {
    let store = Wiring.a2aTasks
    let retention = A2ARetention(maxTasks: A2A.maxTasks, keepFor: A2A.keepFor)
    private let condition = NSCondition()
    private var finished: Set<String> = []

    func load() async -> JSON { await store.load() }

    func mutate<T: Sendable>(_ change: @escaping @Sendable (inout JSON) -> T) async -> T {
        let (result, ids) = await store.mutate { state in
            let result = change(&state)
            return (result, state["tasks"].obj.compactMap { A2A.terminal.contains($0.value["state"].s) ? $0.key : nil })
        }
        record(ids)
        return result
    }

    private func record(_ ids: [String]) {
        condition.lock()
        defer { condition.unlock() }
        finished.formUnion(ids)
        condition.broadcast()
    }

    func wait(for id: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(10)
        while !finished.contains(id) {
            if !condition.wait(until: deadline) { return finished.contains(id) }
        }
        return true
    }
}

extension Base {
    func observeTaskCompletion() -> ObservedTaskStore {
        let store = ObservedTaskStore()
        let old = A2A.server
        addTeardownBlock { A2A.server = old }
        A2A.server = Wiring.makeA2A(store: store)
        return store
    }
}

extension Base {
    /// `xcodebuild` is this shell script, and nothing else of Apple's tools or the keychain answers.
    func fakeXcode(_ script: String) throws {
        let dir = Files.join(tmp, "bin"), old = env("PATH") ?? ""
        let version = "case \"$*\" in *-version*) echo 'Xcode 99.0'; exit;; *-showsdks*) echo '[]'; exit;; esac\n"
        for (name, text) in ["xcodebuild": version + script, "xcrun": "exit 1", "security": "exit 1"] {
            try Files.write(Files.join(dir, name), "#!/bin/sh\n" + text + "\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(dir, name))
        }
        addTeardownBlock { setenv("PATH", old, 1) }
        setenv("PATH", dir + ":" + old, 1)
    }
}

class GitEnvBase: Base {
    func count(_ sql: String, _ args: JSONable?...) throws -> Int { try DB.q(sql, args: args).first!["n"].int }

    func approvalCode() throws -> String {
        let line = try XCTUnwrap((Files.read(Notify.outboxPath()) ?? "").lines.first { $0.contains("studio approve") })
        return String(line.components(separatedBy: "approve ")[1].split(separator: " ")[0])
    }
}

class WorkflowBase: GitEnvBase {
    var p: JSON = .null
    var slug: String { p["slug"].s }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try Config.set("workflow.checks", "sim")
        try Config.set("workflow.release_service", "sim")
        p = try Projects.new("Pocket Pomodoro", parent: tmp, scaffold: false)
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 30)
        try DB.kvSet("sim", ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
        try Config.set("small_fix.enabled", false)      // full-pipeline tests; SmallFixTests turns it on
    }

    /// The next review takes a moment, and this file is there before it ends: a test that QA has added.
    func qaAdds(_ path: String, _ more: JSON = [:]) throws {
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "delay_s": 0.6, "data": more], "codex": ["used_pct": 30, "delay_s": 0.6, "data": more]])
        let writer = Thread {
            for _ in 0..<600 {
                if (try? DB.one("SELECT 1 FROM steps WHERE node='qa' AND state='running'")) ?? nil != nil { try? Files.write(path, "a test"); return }
                usleep(50_000)
            }
        }
        writer.start()
    }

    func steps(_ w: Int) throws -> [String: String] {
        var out: [String: String] = [:]
        for s in try DB.q("SELECT key, provider FROM steps WHERE work_id=? AND state='done'", w) { out[s["key"].s] = s["provider"].s }
        return out
    }

    /// The id under which the next work item's probe reports `id`: a simulated device run is queued before the item is.
    func ofNextItem(_ id: String) throws -> JSON {
        J("W\((try DB.one("SELECT COALESCE(MAX(id), 0) + 1 n FROM work")?["n"].int ?? 1)).\(id)")
    }

    func assertBlocked(_ w: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try Workflow.run(w), file: file, line: line) { e in
            guard case StudioError.blocked = e else { return XCTFail("\(e)", file: file, line: line) }
        }
    }

    func awaitApproval(_ w: Int, file: StaticString = #filePath, line: UInt = #line) -> String {
        var id = ""
        XCTAssertThrowsError(try Workflow.run(w), file: file, line: line) { e in
            guard case StudioError.awaitingApproval(let a) = e else { return XCTFail("\(e)", file: file, line: line) }
            id = a
        }
        return id
    }
}

/// Deterministic stand-in for the Core ML model: one dimension per concept, so synonyms land on the same axis.
struct ConceptEmbedder: Embedder {
    var id = "concept-1"
    static let concepts: [[String]] = [["save", "saving", "persist", "persistence", "progress", "checkpoint"], ["buy", "purchase", "storekit", "payment", "checkout"],
                                       ["crash", "exception", "abort", "fault"], ["wombat"]]
    func embed(_ text: String, query: Bool) -> [Float]? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        var v = ConceptEmbedder.concepts.map { Float(words.intersection($0).count) }
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return nil }
        v = v.map { $0 / norm }
        return v
    }
}

enum Golden {
    /// Report the first changed field without printing a whole catalogue in the test log.
    static func firstDifference(_ expected: JSON, _ actual: JSON, _ path: String) -> String? {
        if expected == actual { return nil }
        switch (expected, actual) {
        case let (.object(a), .object(b)):
            for key in Set(a.keys).union(b.keys).sorted() {
                guard let left = a[key], let right = b[key] else { return "\(path).\(key) is \(a[key] == nil ? "unexpected" : "missing")" }
                if let diff = firstDifference(left, right, path + "." + key) { return diff }
            }
        case let (.array(a), .array(b)):
            guard a.count == b.count else { return "\(path) expected \(a.count) entries, got \(b.count)" }
            for i in a.indices {
                if let diff = firstDifference(a[i], b[i], "\(path)[\(i)]") { return diff }
            }
        default: break
        }
        return "\(path) expected \(expected.dump().cut(300)), got \(actual.dump().cut(300))"
    }

    /// Run- and machine-specific text (temp folders, UUIDs, random hex) replaced by fixed markers.
    static func scrub(_ v: JSON, tmp: String) -> JSON {
        var s = v.dump()
        let tmps = Set([tmp, Files.resolve(NSTemporaryDirectory()), NSTemporaryDirectory()].map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        for t in tmps.filter({ $0.count > 1 }).sorted(by: { $0.count > $1.count }) { s = s.replacingOccurrences(of: t, with: "<tmp>") }
        s = s.replacingOccurrences(of: "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", with: "<uuid>", options: .regularExpression)
        s = s.replacingOccurrences(of: "studio-(codex|gemini)-[0-9a-f]+", with: "studio-$1-<hex>", options: .regularExpression)
        return JSON.parse(s) ?? v
    }

    /// A RunResult as the golden keeps it: every field except wall-clock times (tool calls keep whether they started and ended).
    static func wire(_ r: RunResult) -> JSON {
        ["ok": .bool(r.ok), "provider": J(r.provider), "model": J(r.model), "text": J(r.text), "data": r.data ?? .null,
         "session_id": r.sessionId.map { J($0) } ?? .null, "usage": r.usage, "retries": J(r.retries),
         "tools": .array(r.tools.map { ["name": $0["name"], "error": $0["error"], "started": .bool(!$0["start"].isNull), "ended": .bool(!$0["end"].isNull)] }),
         "cost_usd": r.costUsd.map { .double($0) } ?? .null, "throttled": .bool(r.throttled), "resets_at": r.resetsAt.map { .double($0) } ?? .null,
         "needs_auth": .bool(r.needsAuth), "error": J(r.error)]
    }
}

extension XCTestCase {
    func assertGolden(_ name: String, _ value: JSON, file: StaticString = #filePath, line: UInt = #line) {
        let url = FrameworkBoundaryTests.root.appendingPathComponent("Tests/Fixtures/v1/\(name).json")
        guard let expected = Files.read(url.path).flatMap(JSON.parse) else {
            return XCTFail("Missing or invalid fixture at \(url.path)", file: file, line: line)
        }
        guard let difference = Golden.firstDifference(expected, JSON.parse(value.dump()) ?? value, name) else { return }
        if env("STUDIO_WRITE_FIXTURES") == "1" {                 // after a change that is meant: write them, then read the diff
            XCTAssertNoThrow(try Files.write(url.path, value.dump(indent: 2) + "\n"))
            return XCTFail("written: \(difference)", file: file, line: line)
        }
        let dump = XCTAttachment(data: Data(value.dump(indent: 1).utf8), uniformTypeIdentifier: "public.json")
        dump.name = "\(name)-\(UUID().uuidString).json"
        dump.lifetime = .keepAlways
        add(dump)
        XCTFail(difference, file: file, line: line)
    }
}

/// Versioned contract fixtures (Tests/Fixtures/v1): fixed binary paths, an empty toolkit and stubbed Codex usage, so a
/// contract test sees the same values on every machine. Each owner's file holds its own `…ContractTests`.
class ContractBase: Base {
    private var oldStream = Providers.streamer, oldRpc = Quota.rpc, oldKit: String?, oldBin: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        oldStream = Providers.streamer
        oldRpc = Quota.rpc
        oldKit = env("GAME_STUDIO_TOOLKIT")
        oldBin = Config.studioBinOverride
        addTeardownBlock { [previous = Config.binOverride] in Config.binOverride = previous }
        Config.binOverride = { "/usr/local/bin/\($0)" }
        Config.studioBinOverride = "/opt/studio/studio"
        let kit = Files.join(tmp, "toolkit")
        try Files.mkdir(kit)
        setenv("GAME_STUDIO_TOOLKIT", kit, 1)
        try Config.set("usage_fallback.codex", "always")             // post-run Codex readings come from the (stubbed) app-server
        Quota.rpc = { calls, _ in calls.count == 2 ? [["account": ["planType": "plus"]], Fixtures.codexLimits] : [Fixtures.codexLimits] }
    }

    override func tearDownWithError() throws {
        Providers.streamer = oldStream
        Quota.rpc = oldRpc
        Config.studioBinOverride = oldBin
        if let k = oldKit { setenv("GAME_STUDIO_TOOLKIT", k, 1) } else { unsetenv("GAME_STUDIO_TOOLKIT") }
        try super.tearDownWithError()
    }
}
