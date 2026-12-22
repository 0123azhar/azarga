// Run capture for work items: SwilChain records the evidence (CaptureSession: events, causal links, usage, findings, queries and
// the versioned JSON artifact); Studio decides when to capture, files each execution's artifact under its work item and step,
// and shows it in Diagnostics. Opt-in per work item (payload `capture`); off, nothing is recorded and nothing changes.
// Files: captures/work-<id>/step-<step>.json (the SwilChain artifact, safe by default) + step-<step>.meta.json (Studio's
// association: work, step, node, provider, model); captures/fixtures/ for the build-log fixture. Bounded by the `capture.*` settings.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Captures {
    /// This file at build time: locates studio/app of the checkout the build came from.
    static let sourceFile = #filePath
    public static func dir() -> String { Files.join(Config.gsHome(), "captures") }
    static func workDir(_ work: Int) -> String { Files.join(dir(), "work-\(work)") }

    // ------------------------------------------------------------------ opt-in and limits

    /// Whether the item's next agent runs are captured.
    public static func enabled(_ work: Int) -> Bool { ((try? DB.work(work)) ?? nil)?["payload"]["capture"].truthy == true }

    /// Turns capture on or off for one work item (its payload `capture`); audited.
    public static func setEnabled(_ work: Int, _ on: Bool) throws {
        guard let w = try DB.work(work) else { throw StudioError.value("unknown work \(work)") }
        var payload = w["payload"].obj
        payload["capture"] = on ? true : nil
        try DB.workSet(work, ["payload": JSON.object(payload).dump()])
        try DB.audit("capture.\(on ? "on" : "off")", project: w["project"].str, work: work, [:])
    }

    /// `capture.max_events` per execution, `capture.keep_per_work` artifacts per item, `capture.keep_fixtures` fixture runs.
    static func setting(_ key: String, _ fallback: Int) -> Int { Config.get("capture.\(key)").optInt.map { max(1, $0) } ?? fallback }
    static func limits() -> CaptureLimits { CaptureLimits(maxEvents: setting("max_events", 2000)) }

    /// Names exported verbatim: the provider and model of the run, and the provider tool names in `capture.safe_names`
    /// (built-in tool names, never paths or arguments). Everything else is a capture-local alias.
    static func privacy(_ provider: String, _ model: String?) -> CapturePrivacy {
        let names = Config.get("capture.safe_names").strings
        return CapturePrivacy(safeNames: Set(names + [provider] + (model.map { [$0] } ?? [])))
    }

    // ------------------------------------------------------------------ sessions in flight (the live route and the app read these)

    struct Active { let session: CaptureSession; let meta: JSON }
    private static let lock = NSLock()               // thread-bound: guards `running` across dispatch threads and the app
    private static var running: [String: Active] = [:]

    static func register(_ key: String, _ a: Active?) { lock.withLock { running[key] = a } }
    /// A session in flight by key (`work-<id>/step-<step>` or `fixture`).
    static func session(_ key: String) -> CaptureSession? { lock.withLock { running[key]?.session } }

    /// Captures recording right now: key, meta and event count.
    public static func active() -> [JSON] {
        lock.withLock { running.map { ($0.key, $0.value) } }.sorted { $0.0 < $1.0 }.map { k, a in
            var j = a.meta
            j["key"] = J(k)
            j["events"] = J(a.session.snapshot().events.count)
            return j
        }
    }

    /// A capture for one agent run of a work item, when the item opted in; nil records nothing.
    static func begin(work: Int, step: Int, node: String, specialist: String, provider: String, model: String?) -> CaptureSession? {
        guard enabled(work) else { return nil }
        let s = CaptureSession(scenario: "studio.dispatch", privacy: privacy(provider, model), limits: limits())
        register("work-\(work)/step-\(step)", Active(session: s, meta: ["work": J(work), "step": J(step), "node": J(node), "specialist": J(specialist),
                                                                       "provider": J(provider), "model": J(model), "started": J(now())]))
        return s
    }

    /// Finalizes the run's capture and files it under its item and step. Errors are logged, never thrown: capture must not fail a run.
    static func finish(_ s: CaptureSession?, work: Int, step: Int, ok: Bool) {
        guard let s else { return }
        let key = "work-\(work)/step-\(step)"
        let meta = lock.withLock { running.removeValue(forKey: key)?.meta } ?? [:]
        do { _ = try save(s.finalize(), meta: meta.merging(["ok": J(ok)]), dir: workDir(work), name: "step-\(step)", keep: setting("keep_per_work", 20)) }
        catch { Activity.append(work, "capture of step \(step) not saved: \(error)") }
    }

    /// Writes an artifact and its meta next to it, then keeps the newest `keep` in that folder. Returns the artifact's path.
    @discardableResult
    static func save(_ a: CaptureArtifact, meta: JSON, dir: String, name: String, keep: Int) throws -> String {
        try Files.mkdir(dir)
        let path = Files.join(dir, "\(name).json")
        try a.jsonData().write(to: URL(fileURLWithPath: path))
        var m = meta
        m["path"] = J(path); m["events"] = J(a.events.count); m["saved"] = J(now())
        let t = a.totals
        m["totals"] = ["backend_retries": J(t.backendRetries), "tool_requests": J(t.toolRequests), "tool_executions": J(t.toolExecutions),
                       "tool_retries": J(t.toolRetries), "model_responses": J(t.modelResponses)]
        m["findings"] = J(a.findings.map(\.code.rawValue))
        try Files.write(Files.join(dir, "\(name).meta.json"), m.dump())
        for o in metas(dir).dropFirst(keep) {
            let base = o["path"].s
            for f in [base, String(base.dropLast(".json".count)) + ".meta.json"] { try? FileManager.default.removeItem(atPath: f) }
        }
        return path
    }

    /// The item's captured executions, newest first: the meta of each (work, step, node, provider, model, path, totals, findings).
    public static func list(_ work: Int) -> [JSON] { metas(workDir(work)) }
    /// Build-log fixture runs, newest first.
    public static func fixtures() -> [JSON] { metas(Files.join(dir(), "fixtures")) }
    static func metas(_ d: String) -> [JSON] {
        Files.ls(d).filter { $0.hasSuffix(".meta.json") }.compactMap { JSON.parse(Files.read(Files.join(d, $0))) }
            .filter { Files.exists($0["path"].s) }.sorted { $0["saved"].dbl > $1["saved"].dbl }
    }

    /// Steps of a work item that have a capture, for marking the waterfall's agent spans (span ref `step:<id>`).
    public static func capturedSteps(_ work: Int) -> Set<Int> { Set(list(work).map { $0["step"].int }) }

    /// Reads a saved artifact (any file in SwilChain's capture JSON or JSONL format).
    public static func load(_ path: String) throws -> CaptureArtifact {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        if path.hasSuffix(".jsonl") { return try CaptureArtifact.decode(jsonl: String(decoding: data, as: UTF8.self)) }
        return try CaptureArtifact.decode(data)
    }

    /// The regression test for an exported build-log capture: its working directory (studio/app of the checkout this build came
    /// from) and a copyable command. It tests against this process's SWILCHAIN_PATH, else the sibling checkout check.sh would use,
    /// else the pinned release.
    public static func testCommand(_ file: String) -> (dir: String, command: String) { testCommand(file, source: sourceFile) }

    static func testCommand(_ file: String, source: String) -> (dir: String, command: String) {
        let dir = source.components(separatedBy: "/Sources/StudioCore/")[0]                 // studio/app, wherever this file is below it
        let repo = ((dir as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let sibling = ["swilchain-public", "swilchain"].map { Files.join((repo as NSString).deletingLastPathComponent, $0) }.first { Files.exists(Files.join($0, "Package.swift")) }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let local = (ProcessInfo.processInfo.environment["SWILCHAIN_PATH"] ?? sibling).map { "SWILCHAIN_PATH=\(q($0)) " } ?? ""
        return (dir, "cd \(q(dir)) && \(local)SWILCHAIN_CAPTURE=\(q(file)) swift test --filter CaptureDiagnosticsTests/testExportedBuildLogCapture")
    }

    /// Exports an artifact byte for byte to `to` (the app's Save panel) and returns `to`.
    @discardableResult
    public static func export(_ path: String, to: String) throws -> String {
        let a = try load(path)                                      // only a valid artifact is exported
        try a.jsonData().write(to: URL(fileURLWithPath: to))
        return to
    }
}

// MARK: - Inspection: SwilChain's queries as JSON for the app, the live route and tests

public enum CaptureInspect {
    /// Header: scenario, format, open, totals, dropped, findings.
    public static func summary(_ a: CaptureArtifact) -> JSON {
        let t = a.totals
        return ["scenario": J(a.scenario), "format_version": J(a.formatVersion), "open": J(a.open), "events": J(a.events.count),
                "totals": ["turns": J(t.turns), "model_responses": J(t.modelResponses), "tool_requests": J(t.toolRequests),
                           "tool_executions": J(t.toolExecutions), "tool_retries": J(t.toolRetries), "model_retries": J(t.modelRetries),
                           "backend_retries": J(t.backendRetries), "tool_results": J(t.toolResults)],
                "dropped": ["events": J(a.dropped.events), "links": J(a.dropped.links), "late": J(a.dropped.late)],
                "findings": .array(a.findings.map(finding))]
    }

    /// One row per event in id order: what the timeline shows. A start event carries its end's duration and outcome.
    public static func rows(_ a: CaptureArtifact) -> [JSON] {
        var ends: [CaptureEventID: CaptureEvent] = [:]
        for e in a.events { if let s = e.link(.endOf)?.target { ends[s] = e } }
        return a.events.map { e in
            let end = ends[e.id]
            return ["id": J(e.id.rawValue), "label": J(e.id.description), "kind": J(e.kind.rawValue), "name": J(e.name), "attempt": J(e.attempt),
                    "step": J(e.step), "position": J(e.position), "at_ms": J(Double(e.atNs) / 1e6),
                    "dur_ms": J((e.durationNs ?? end?.durationNs).map { Double($0) / 1e6 }),
                    "outcome": J((e.outcome ?? end?.outcome)?.rawValue), "reason": J((e.reason ?? end?.reason)?.rawValue),
                    "unknown": J(e.links.contains { $0.target == nil })]
        }
    }

    /// Why `id` happened and what followed: immediate causes (an unknown target says so), the primary chain to a root or an
    /// unknown, the ancestry, the successors, the cost and the findings about it.
    public static func explain(_ a: CaptureArtifact, _ id: Int) -> JSON {
        let eid = CaptureEventID(rawValue: id), why = a.why(eid), index = Dictionary(a.events.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        func ref(_ i: CaptureEventID?) -> JSON {
            guard let i else { return ["id": .null, "label": "unknown", "kind": "unknown"] }
            return ["id": J(i.rawValue), "label": J(i.description), "kind": J(index[i]?.kind.rawValue ?? "missing"), "name": J(index[i]?.name)]
        }
        let end: String
        switch why.end {
        case .root(let r): end = "root \(r)"
        case .unknown(let rel): end = "unknown: the provider did not say (\(rel))"
        case .evicted(let e): end = "evicted \(e)"
        case .noCause(let e): end = "no recorded cause at \(e)"
        case .missing: end = "not in the capture"
        }
        let c = a.cost(eid)
        return ["subject": ref(eid), "text": J(why.description), "end": J(end),
                "causes": .array(why.causes.map { l in ref(l.target).merging(["relation": J(l.relation.rawValue), "known": J(l.target != nil), "position": J(l.position)]) }),
                "chain": .array(why.chain.map { ref($0.event).merging(["via": J($0.via.rawValue)]) }),
                "unknown_links": J(why.unknownLinks.map(\.rawValue)),
                "ancestry": .array(why.ancestry.map(ref)), "successors": .array(a.successors(of: eid).map(ref)),
                "cost": ["elapsed_ms": J(c.elapsedNs.map { Double($0) / 1e6 }), "executions": J(c.executions), "responses": J(c.responses),
                         "input": J(c.inputTokens), "cached": J(c.cachedTokens), "output": J(c.outputTokens), "usd": J(c.costUsd),
                         "sources": J(c.costSources.map(\.rawValue)), "partial": J(c.partial), "text": J(c.description)],
                "findings": .array(a.findings.filter { $0.subject == eid }.map(finding))]
    }

    static func finding(_ f: CaptureFinding) -> JSON {
        ["code": J(f.code.rawValue), "severity": J(f.severity.rawValue), "subject": J(f.subject?.rawValue), "text": J(f.description), "remediation": J(f.remediation)]
    }
}

extension JSON {
    /// This object with `other`'s keys set.
    func merging(_ other: JSON) -> JSON {
        var o = obj
        for (k, v) in other.obj { o[k] = v }
        return .object(o)
    }
}
