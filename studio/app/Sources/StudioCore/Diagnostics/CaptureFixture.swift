// The shared build-log diagnostics fixture (SwilChain Examples/BuildLogDiagnostics.swift; Examples is not a product, so its scripted
// inputs are repeated here unchanged): one MockLLM response asks read_build_log for CompileSwift (request A) and Ld (request B).
// A's first attempt reports a retryable "log busy" after B finished; A retries once under a two-attempt policy and succeeds; the
// next model call reads both results in request order. Gates make the overlap deterministic and `hold` can stop A's second attempt
// inside the tool body for live inspection. Synthetic and local: no provider, no credentials, no tokens.
// CaptureLab runs a fresh fixture per run in the app (Diagnostics), the live route (CaptureLive) and tests, and files the artifact.
@_spi(Internal) import SwilChainCore
import Foundation
import os

final class FixtureGate: Sendable {
    let name: String
    private let isOpen: OSAllocatedUnfairLock<Bool>
    init(_ name: String, open: Bool = false) { self.name = name; isOpen = OSAllocatedUnfairLock(initialState: open) }
    func open() { isOpen.withLock { $0 = true } }
    var opened: Bool { isOpen.withLock { $0 } }
    /// Waits until opened; gives up after `limit` seconds so a broken run never hangs.
    func wait(limit: Double = 30) async throws {
        let end = Date().addingTimeInterval(limit)
        while !opened {
            guard Date() < end else { throw StudioError.value("fixture gate \(name) did not open within \(Int(limit)) s") }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

/// Entries into the tool body per build step, counted by the stub itself: an oracle independent of the capture.
final class FixtureCounter: Sendable {
    private let counts = OSAllocatedUnfairLock(initialState: [String: Int]())
    func enter(_ key: String) -> Int { counts.withLock { $0[key, default: 0] += 1; return $0[key]! } }
    subscript(key: String) -> Int { counts.withLock { $0[key] ?? 0 } }
}

/// One fresh fixture: its model, counters and gates are single-use.
struct BuildLogFixture {
    static let scenario = "build-log"
    static let privacy = CapturePrivacy(safeNames: ["builder", "read_build_log", "mock:model"], verbatimProviderIds: true)
    static let usage = Usage(input: 120, cached: 20, output: 30, costUsd: 0.0012)
    static let sentinel = "sentinel-7f3a"
    static func path(_ step: String) -> String { "/Users/\(sentinel)/Private/\(step).log" }

    let counts = FixtureCounter()
    let aEntered = FixtureGate("aEntered"), bEntered = FixtureGate("bEntered"), bDone = FixtureGate("bDone")
    let hold: FixtureGate
    let agent: ToolAgent
    let input = AgentInput(text: "Why did the build fail?", thread: "\(BuildLogFixture.sentinel)-thread")

    init(holdSecondAttempt: Bool = false) {
        var usage = Self.usage
        usage.costSource = .provider
        let model = MockLLM([
            .toolCalls([ToolCall(id: "toolu_A", name: "read_build_log", arguments: ["step": "CompileSwift", "path": .string(Self.path("CompileSwift"))]),
                        ToolCall(id: "toolu_B", name: "read_build_log", arguments: ["step": "Ld", "path": .string(Self.path("Ld"))])]),
            .text("CompileSwift recovered after one retry; Ld linked."),
        ], usage: usage)
        hold = FixtureGate("hold", open: !holdSecondAttempt)
        let bDone = bDone
        let gates = Hooks(afterTool: { call, result, _ in
            if call.arguments["step"].s == "Ld" { bDone.open() }               // A's first attempt fails after B finished
            return result
        })
        agent = ToolAgent(name: "builder", llm: model, tools: [BuildLogTool(counts: counts, aEntered: aEntered, bEntered: bEntered, bDone: bDone, hold: hold)],
                          settings: ToolAgent.Settings(parallelToolCalls: 2),
                          middleware: [gates, ToolRetryPolicy(tools: ["read_build_log"], maxAttempts: 2)],
                          queue: DispatchQueue(label: "fixture.read_build_log", attributes: .concurrent))
    }

    /// Lets A's second attempt go on. The other gates open only when their step is done, or A could fail before B finished.
    func release() { hold.open() }
}

/// read_build_log: CompileSwift is busy on its first read (after Ld finished); B returns once A's first attempt is in the body.
private struct BuildLogTool: Tool {
    let counts: FixtureCounter
    let aEntered: FixtureGate, bEntered: FixtureGate, bDone: FixtureGate, hold: FixtureGate
    let name = "read_build_log", description = "Reads one build step's log."
    var params: [ToolParam] { [ToolParam(name: "step", type: "string"), ToolParam(name: "path", type: "string")] }
    var inputSchema: JSONSchema { .object(params) }
    var hints: ToolHints { ToolHints(readOnly: true) }
    func call(_ args: JSON) async throws -> String {
        let n = counts.enter(args["step"].s)
        if args["step"].s == "CompileSwift" {
            if n == 1 {
                aEntered.open()
                try await bDone.wait()
                throw RetryableToolError("log busy: \(args["path"].s)")
            }
            try await hold.wait(limit: 600)                                     // held for live inspection until released
            return "OK: CompileSwift: 0 errors"
        }
        bEntered.open()
        try await aEntered.wait()                                               // both first attempts are in flight
        return "OK: Ld: linked"
    }
}

/// Runs the build-log fixture in this process, one at a time, and files its artifact under captures/fixtures/.
public final class CaptureLab: @unchecked Sendable {   // unchecked: every stored property is guarded by `lock`
    public static let shared = CaptureLab()
    private let lock = NSLock()                         // thread-bound: guards the run in flight
    private var fixture: BuildLogFixture?, session: CaptureSession?, done: DispatchSemaphore?, failure: String?

    /// Starts a fresh fixture run. `hold` stops A's second attempt inside the tool body until ``release()``.
    @discardableResult
    public func begin(hold: Bool) throws -> JSON {
        let f = BuildLogFixture(holdSecondAttempt: hold)
        let s = CaptureSession(scenario: BuildLogFixture.scenario, privacy: BuildLogFixture.privacy)
        let sem = DispatchSemaphore(value: 0)
        try lock.withLock {
            guard session == nil else { throw StudioError.value("a fixture run is in progress; release or finish it first") }
            (fixture, session, done, failure) = (f, s, sem, nil)
        }
        Captures.register("fixture", .init(session: s, meta: ["fixture": "build-log", "started": J(now()), "hold": J(hold)]))
        Task.detached { [weak self] in
            do { _ = try await s.run { try await f.agent.respond(f.input) } } catch { self?.lock.withLock { self?.failure = "\(error)" } }
            sem.signal()
        }
        return state()
    }

    /// The run in flight: whether it records, its event count, whether A's second attempt is held, and the selected events so far.
    public func state() -> JSON {
        let (f, s) = lock.withLock { (fixture, session) }
        guard let s else { return ["active": false] }
        let snap = s.snapshot()
        var j: JSON = ["active": J(s.isActive), "events": J(snap.events.count), "held": J(f.map { !$0.hold.opened && $0.counts["CompileSwift"] >= 2 } ?? false)]
        j["selected"] = Self.selection(snap)
        return j
    }

    /// The live session's answer for one event (the same query the saved artifact answers).
    public func explain(_ id: Int) -> JSON? {
        guard let s = lock.withLock({ session }) else { return nil }
        return CaptureInspect.explain(s.snapshot(), id)
    }

    /// Ends the hold on A's second attempt.
    public func release() { lock.withLock { fixture }?.release() }

    /// Waits for the run (releasing it first), finalizes, saves and returns the saved artifact's path and its selected events.
    public func finish(timeout: Double = 60) throws -> JSON {
        guard let (f, s, sem) = lock.withLock({ session.map { (fixture!, $0, done!) } }) else { throw StudioError.value("no fixture run in progress") }
        f.release()
        let finished = sem.wait(timeout: .now() + timeout) == .success
        let artifact = s.finalize()
        let failed = lock.withLock { () -> String? in
            defer { (fixture, session, done) = (nil, nil, nil) }
            return failure
        }
        Captures.register("fixture", nil)
        let path = try Captures.save(artifact, meta: ["fixture": "build-log", "ok": J(finished && failed == nil), "error": J(failed),
                                                       "executions": ["CompileSwift": J(f.counts["CompileSwift"]), "Ld": J(f.counts["Ld"])]],
                                     dir: Files.join(Captures.dir(), "fixtures"), name: "build-log-\(fmtTime(now(), "yyyyMMdd-HHmmss"))-\(randomHex(2))",
                                     keep: Captures.setting("keep_fixtures", 10))
        if !finished { throw StudioError.value("fixture did not finish within \(Int(timeout)) s (saved what was recorded: \(path))") }
        if let failed { throw StudioError.value("fixture run failed: \(failed) (saved: \(path))") }
        return ["path": J(path), "selected": Self.selection(artifact), "summary": CaptureInspect.summary(artifact)]
    }

    /// A fresh run to completion: what the Diagnostics button and the first-launch path do.
    public func run() throws -> JSON {
        try begin(hold: false)
        return try finish()
    }

    /// The fixture's events selected by structure, never by name or timeline order: M1 (step 1's response), A and B (its
    /// requests at positions 0 and 1), A's attempts, A's retry decision, B's attempt, the next model call.
    static func selection(_ a: CaptureArtifact) -> JSON {
        guard let m1 = try? a.single(.modelResponded, where: { $0.step == 1 }) else { return [:] }
        var j: JSON = ["m1": J(m1.id.rawValue)]
        if let r = try? a.toolRequest(issuedBy: m1.id, position: 0) {
            j["a"] = J(r.id.rawValue)
            let ex = a.executions(of: r.id)
            j["a_attempts"] = J(ex.map(\.id.rawValue))
            if ex.count > 1 { j["a_second"] = J(ex[1].id.rawValue); j["retry"] = J(ex[1].link(.enabledBy)?.target?.rawValue) }
        }
        if let r = try? a.toolRequest(issuedBy: m1.id, position: 1) { j["b"] = J(r.id.rawValue); j["b_attempts"] = J(a.executions(of: r.id).map(\.id.rawValue)) }
        if let m2 = try? a.single(.modelRequested, where: { $0.step == 2 }) { j["next_model_call"] = J(m2.id.rawValue) }
        return j
    }
}
