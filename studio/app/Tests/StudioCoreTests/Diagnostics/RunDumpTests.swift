// Debug bundle and live diagnostics: computed triage, redacted database snapshot, guarded read-only SQL, logs, traces,
// environment, and the replay of a work item on the Sim provider in a scratch home.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class RunDumpTests: WorkflowBase {
    func testBundleTriagesSnapshotsAndRedacts() throws {
        let w = try Projects.enqueue(slug, "fix", "Crash on launch", payload: ["instructions": "Fix the crash"])
        try Files.write(Activity.path(w), "raw line \u{1b}[31mred\u{1b}[0m\n-----BEGIN RSA PRIVATE KEY-----\nMIIsecretbody\n-----END RSA PRIVATE KEY-----\n")
        try Config.set("notify.ntfy.token", "tk_supersecret")
        try DB.kvSet("approval_hmac_key", "deadbeefcafe")
        try DB.x("INSERT INTO notifications(ts,channel,urgency,project,subject,body) VALUES(?,?,?,?,?,?)",
                 now(), "sim", "normal", slug, "Approve", "Approve on the Mac: studio approve ABCD-EFGH")
        // problems the triage has to find
        try DB.x("INSERT INTO approvals(id,project,work_id,action,state,requested,expires) VALUES('ap1',?,?,'release','pending',?,?)", slug, w, now() - 7200, now() - 3600)
        let other = try Projects.enqueue(slug, "feature", "Done thing")
        try DB.workSet(other, ["state": "done"])
        _ = try DB.leaseAcquire("repo:\(slug)", "work:\(other)")
        for i in 0..<3 { Spans.close(Spans.open("step", "build", work: w, project: slug), ok: false, error: "xcodebuild exited 65 in /tmp/x\(i)") }
        Spans.open("step", "plan", work: other, project: slug)

        let d = try RunDump.make(w)
        let readme = Files.read(Files.join(d, "README.md")) ?? ""
        for s in ["Focus: work #\(w)", "quick_check ok", "past their deadline", "held by work #\(other)", "3× step build", "never closed", "replay.sh"] {
            XCTAssertTrue(readme.contains(s), "\(s) missing from\n\(readme)")
        }
        XCTAssertTrue(RunDump.summary(d).contains { $0.hasPrefix("✗") })
        XCTAssertTrue(RunDump.prompt(d).contains(d))

        // the snapshot: the whole database, one file, secrets replaced in the file itself, derived index emptied
        let snap = try Diag.Handle(Files.join(d, "studio.db"))
        XCTAssertEqual(try snap.rows("SELECT title FROM work WHERE id=?", [w]).rows.first?.first?.s, "Crash on launch")
        XCTAssertEqual(try snap.rows("SELECT value FROM kv WHERE key='approval_hmac_key'").rows.first?.first?.s, "<redacted>")
        let body = try snap.rows("SELECT body FROM notifications WHERE subject='Approve'").rows.first?.first?.s ?? ""
        XCTAssertTrue(body.contains("studio approve <redacted>") && !body.contains("ABCD"), body)
        XCTAssertEqual(try snap.rows("SELECT COUNT(*) FROM rag_vec").rows.first?.first?.int, 0)
        XCTAssertFalse(Files.exists(Files.join(d, "studio.db-wal")))
        XCTAssertTrue(Files.read(Files.join(d, "schema.md"))?.contains("- `work` (") ?? false)

        // settings and logs: redacted, otherwise as they are
        let overrides = Files.read(Files.join(d, "config", "overrides.json")) ?? ""
        XCTAssertTrue(overrides.contains("ntfy") && !overrides.contains("tk_supersecret"), overrides)
        let log = Files.read(Files.join(d, "works", "\(w)", "activity.log")) ?? ""
        XCTAssertTrue(log.hasPrefix("raw line \u{1b}[31mred\u{1b}[0m\n"), log)
        XCTAssertFalse(log.contains("MIIsecretbody"), log)
        XCTAssertNotNil(JSON.parse(Files.read(Files.join(d, "works", "\(w)", "diagnose.json")))?["verdict"].arr.first)

        // traces for Perfetto and OpenTelemetry, environment, replay script
        let events = JSON.parse(Files.read(Files.join(d, "trace.json")))?["traceEvents"].arr ?? []
        XCTAssertTrue(events.contains { $0["name"].s == "step build" && $0["ph"].s == "X" && $0["args"]["failed"].truthy })
        let spans = JSON.parse(Files.read(Files.join(d, "otlp.json")))?["resourceSpans"][0]["scopeSpans"][0]["spans"].arr ?? []
        XCTAssertTrue(spans.contains { $0["status"]["code"].int == 2 && $0["traceId"].s.count == 32 && $0["spanId"].s.count == 16 })
        let env = JSON.parse(Files.read(Files.join(d, "env.json")))
        XCTAssertFalse(env?["toolchain"]["git"].s.isEmpty ?? true)
        XCTAssertTrue(env?["providers"]["claude"]["simulated"].truthy ?? false)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: Files.join(d, "replay.sh")))
        XCTAssertEqual(Sh.run(["bash", "-n", Files.join(d, "replay.sh")]).code, 0)
    }

    func testReadOnlySQLIsGuarded() throws {
        _ = try Projects.enqueue(slug, "fix", "A")
        XCTAssertEqual(try Diag.sql("SELECT COUNT(*) AS n FROM work").rows, ["1"])
        for bad in ["DELETE FROM work", "UPDATE work SET title='x'", "CREATE TABLE t(x)", "ATTACH DATABASE '\(tmp)/x.db' AS x",
                    "PRAGMA journal_mode=DELETE", "PRAGMA writable_schema=1", "SELECT 1; DELETE FROM work", ""] {
            XCTAssertThrowsError(try Diag.sql(bad), bad)
        }
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM work")?["n"].int, 1)
        XCTAssertFalse(Files.exists(Files.join(tmp, "x.db")))
        let r = try Diag.sql("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<50) SELECT i FROM n", offset: 20)
        XCTAssertEqual(r.rows.first, "21")
        XCTAssertTrue(r.more)
        XCTAssertFalse(try Diag.sql("PRAGMA table_info(work)").rows.isEmpty)
        XCTAssertThrowsError(try Diag.Handle(Config.dbPath()).rows("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n) SELECT COUNT(*) FROM n", timeout: 0.3))
        try DB.kvSet("approval_hmac_key", "deadbeef")
        XCTAssertEqual(try Diag.sql("SELECT key, value FROM kv WHERE key='approval_hmac_key'").rows, ["approval_hmac_key\t<redacted>"])
    }

    func testSQLConsoleNeverReturnsSecretValuesInAnyShape() throws {
        try DB.kvSet("approval_hmac_key", "deadbeefcafe1234")
        try DB.kvSet("ui_theme", "dark")
        for q in ["SELECT value FROM kv WHERE key='approval_hmac_key'", "SELECT value AS v FROM kv WHERE key='approval_hmac_key'",
                  "SELECT hex(value) FROM kv WHERE key='approval_hmac_key'", "SELECT substr(value, 2) x FROM kv WHERE key='approval_hmac_key'",
                  "SELECT group_concat(value) FROM kv", "SELECT * FROM kv", "SELECT k.value FROM kv k JOIN kv j ON j.key=k.key"] {
            let out = try Diag.sql(q, limit: 100).rows.joined(separator: "\n")
            XCTAssertFalse(out.contains("deadbeef") || out.contains("eadbeefcafe") || out.contains("6465616462656566"), q)
        }
        for q in ["SELECT value FROM main.kv", "SELECT hex(value) FROM main.kv WHERE key='approval_hmac_key'"] {
            XCTAssertThrowsError(try Diag.sql(q), q)
        }
        XCTAssertEqual(try Diag.sql("SELECT value FROM kv WHERE key='ui_theme'").rows, ["\"dark\""])
        XCTAssertEqual(try Diag.sql("SELECT value FROM kv WHERE key='approval_hmac_key'").rows, ["<redacted>"])
    }

    // The redacting temp view that shadows kv/prefs (69e4327) answered unqualified PRAGMA table_info: `value` lost its type and
    // `key` its primary-key flag in the console, `studio diag schema`, schema.md and the Diagnostics page.
    func testSchemaOfShadowedTablesIsTheRealTable() throws {
        XCTAssertEqual(try Diag.sql("PRAGMA table_info(kv)").rows, ["0\tkey\tTEXT\t0\tNULL\t1", "1\tvalue\tTEXT\t0\tNULL\t0"])
        XCTAssertEqual(try Diag.sql("pragma TABLE_XINFO ( \"prefs\" )").rows.count, 4)
        XCTAssertEqual(try Diag.tables().first { $0.name == "kv" }?.cols, ["key TEXT", "value TEXT"])
    }

    func testLiveActionsThroughOwnerToolAndCLI() throws {
        let w = try Projects.enqueue(slug, "fix", "Bounce")
        try Files.write(Activity.path(w), (1...30).map { "line \($0)" + ($0 == 7 ? " ERROR boom sk-abcdefghijklmnopqrstuv" : "") }.joined(separator: "\n") + "\n")
        Spans.close(Spans.open("step", "build", work: w, project: slug), ok: false, error: "boom")
        let mcp = OwnerMCP()
        func call(_ a: JSON) -> String { mcp.call("studio_diagnostics", a) }
        XCTAssertTrue(call(["action": "triage"]).hasPrefix("OK: "))
        XCTAssertTrue(call(["action": "schema"]).contains("\napprovals ("))
        let grep = call(["action": "grep", "file": "work:\(w)", "pattern": "error"])
        XCTAssertTrue(grep.contains("7: line 7 ERROR boom <redacted>"), grep)
        XCTAssertTrue(call(["action": "log", "file": "work-\(w).log", "line": 29]).contains("line 30"))
        XCTAssertTrue(call(["action": "log", "file": "../studio/studio.db"]).hasPrefix("FAIL"))
        XCTAssertTrue(call(["action": "trace", "work": .int(w)]).contains("step build"))
        XCTAssertTrue(call(["action": "diagnose", "work": .int(w)]).hasPrefix("OK"))
        XCTAssertTrue(call(["action": "sql", "query": "DROP TABLE work"]).hasPrefix("FAIL"))
        XCTAssertTrue(call(["action": "nope"]).hasPrefix("FAIL"))
        XCTAssertTrue(CLI.main(["diag", "sql", "SELECT title FROM work WHERE id=\(w)"]).out.contains("\nBounce"))
        XCTAssertTrue(CLI.main(["diag", "logs"]).out.contains("work-\(w).log"))
    }

    func testRemoteAppsGetSummariesButNotRawDataUnlessAllowed() throws {
        let w = try Projects.enqueue(slug, "fix", "Remote")
        let remote = OwnerMCP(actor: "remote")
        XCTAssertTrue(remote.call("studio_diagnostics", ["action": "sql", "query": "SELECT 1"]).hasPrefix("FAIL: database queries, logs and briefs stay on the Mac"))
        XCTAssertTrue(remote.call("studio_diagnostics", ["action": "log", "file": "work:\(w)"]).hasPrefix("FAIL"))
        XCTAssertTrue(remote.call("studio_diagnostics", ["action": "brief", "pattern": "no-such-tool"]).contains("stay on the Mac"), "a brief quotes messages")
        for summary in ["triage", "patterns", "time"] { XCTAssertTrue(remote.call("studio_diagnostics", ["action": J(summary)]).hasPrefix("OK"), summary) }
        XCTAssertTrue(remote.call("studio_diagnostics", ["action": "diagnose", "work": .int(w)]).hasPrefix("OK"))
        XCTAssertTrue(OwnerMCP().call("studio_diagnostics", ["action": "sql", "query": "SELECT 1"]).hasPrefix("OK"), "local apps are not limited")
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM audit WHERE event='remote.diagnostics_blocked'")?["n"].int, 3)
        XCTAssertEqual(Security.checkup(verifyAudit: false).first { $0["id"].s == "remote_diagnostics" }?["state"].s, "ok")
        try Config.set("security.remote.diagnostics", true)
        XCTAssertTrue(remote.call("studio_diagnostics", ["action": "sql", "query": "SELECT 1"]).hasPrefix("OK"))
        XCTAssertEqual(Security.checkup(verifyAudit: false).first { $0["id"].s == "remote_diagnostics" }?["state"].s, "warn")
    }

    func testDiagnosticsPageData() throws {
        let w = try Projects.enqueue(slug, "fix", "Waterfall")
        let step = Spans.open("step", "build", work: w, project: slug)
        Spans.close(Spans.open("agent", "engineer", work: w, project: slug, parent: step, provider: "codex"), ok: false, error: "boom sk-abcdefghijklmnopqrstuv")
        let spans = try Diag.waterfall(w)
        XCTAssertEqual(spans.map { $0["depth"].int }, [0, 1])
        XCTAssertEqual(spans.map { $0["state"].s }, ["open", "failed"])
        XCTAssertTrue(spans[1]["error"].s.contains("<redacted>") && !spans[1]["error"].s.contains("sk-abc"))
        // A long item is cut among the calls that went well, never among steps, agents and failures.
        for i in 1...5 { Spans.close(Spans.open("tool", "t\(i)", work: w, project: slug, parent: step), ok: i != 5, error: i == 5 ? "late" : "") }
        XCTAssertEqual(try Diag.waterfall(w, limit: 3).map { $0["name"].s }, ["build", "engineer", "t1", "t5"])
        let trace = try Diag.exportTrace(w)
        XCTAssertTrue(JSON.parse(Files.read(trace))?["traceEvents"].arr.contains { $0["name"].s == "agent engineer" } ?? false)
        XCTAssertTrue(Files.exists(trace.replacingOccurrences(of: "-trace.json", with: "-otlp.json")))
        XCTAssertThrowsError(try Diag.exportTrace(9999))

        try Files.write(Activity.path(w), (1...30).map { "line \($0)" + ($0 % 10 == 0 ? " ERROR" : "") }.joined(separator: "\n") + "\n")
        let all = try Diag.logLines("work:\(w)", last: 5), errs = try Diag.logLines("work:\(w)", filter: "error")
        XCTAssertEqual(all.total, 30); XCTAssertEqual(all.lines.map(\.n), [26, 27, 28, 29, 30])
        XCTAssertEqual(errs.matched, 3); XCTAssertEqual(errs.lines.first?.text, "line 10 ERROR")
        XCTAssertThrowsError(try Diag.logLines("work:\(w)", filter: "("))
        XCTAssertEqual(try Diag.table("SELECT 'a' AS x, NULL AS y").rows, [["a", "NULL"]])

        // retention: an item keeps its newest 3 test results until 2 days after it ended or its app was deleted; build caches only on request
        let art = Config.artifacts(slug), dir = Config.artifacts(slug, w), results = { Files.ls(dir).filter { $0.hasSuffix(".xcresult") } }
        for i in 1...5 {
            let r = Files.join(Config.artifacts(slug, w), "test-macos-\(i).xcresult")
            try Files.write(Files.join(r, "Info.plist"), "x")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 10) * 86400)], ofItemAtPath: r)
        }
        try Files.write(Files.join(art, "DerivedData-macos", "x"), "cache")
        Diag.tidyArtifacts(force: true)
        XCTAssertEqual(results(), ["test-macos-3.xcresult", "test-macos-4.xcresult", "test-macos-5.xcresult"])
        try DB.workSet(w, ["state": "done"])
        Diag.tidyArtifacts(force: true)
        XCTAssertEqual(results().count, 3, "it has only just ended")
        try DB.x("UPDATE work SET state='blocked', updated=? WHERE id=?", now() - 3 * 86400, w)
        Diag.tidyArtifacts(force: true)
        XCTAssertEqual(results().count, 3, "it still waits for the owner")
        try DB.x("UPDATE projects SET state='deleted' WHERE slug=?", slug)
        Diag.tidyArtifacts(force: true)
        XCTAssertEqual(results(), [])
        try DB.x("UPDATE projects SET state='active' WHERE slug=?", slug)
        try Files.write(Files.join(Config.artifacts(slug, w), "test-macos-6.xcresult", "Info.plist"), "x")
        try DB.x("UPDATE work SET state='done' WHERE id=?", w)
        Diag.tidyArtifacts(force: true)
        XCTAssertEqual(results(), [])
        XCTAssertTrue(Diag.disk(xcode: false)["rows"].arr.contains { $0["name"].s == "\(slug): build caches" })
        _ = try Diag.clearBuildCaches()
        XCTAssertFalse(Files.exists(Files.join(art, "DerivedData-macos")))

        // bundles: listed with their triage counts and items, removed only inside the diagnostics folder
        let d = try RunDump.make(w)
        XCTAssertEqual(RunDump.bundles().first?["path"].s, d)
        XCTAssertEqual(RunDump.bundles().first?["works"].arr.map(\.int).contains(w), true)
        XCTAssertThrowsError(try RunDump.remove(tmp))
        XCTAssertFalse(Replay.launch(bundle: tmp, work: w).ok)
        try RunDump.remove(d)
        XCTAssertTrue(RunDump.bundles().isEmpty)
    }

    func testReplayRerunsAnItemOnTheSimProviderInAScratchHome() throws {
        let w = try Projects.enqueue(slug, "fix", "Crash on launch", payload: ["instructions": "Fix the crash"])
        let d = try RunDump.make(w), real = Config.gsHome(), repo = p["repo"].s
        let head = Git.head(repo)
        XCTAssertThrowsError(try Replay.run(bundle: d, work: w), "refuses a home that already holds a studio")
        let scratch = Files.join(d, "replay", "\(w)-test")
        try Files.mkdir(scratch)
        setenv("GAME_STUDIO_HOME", scratch, 1)
        defer { setenv("GAME_STUDIO_HOME", real, 1) }
        let r = try Replay.run(bundle: d, work: w)
        let st = try DB.work(w)?["state"].s ?? ""
        XCTAssertFalse(["queued", "running", "cancelled"].contains(st), r.lines.joined(separator: "\n"))
        XCTAssertTrue(r.head.contains("replayed on the Sim provider: \(st)"))
        XCTAssertEqual(try DB.project(slug)?["repo"].s, Files.join(scratch, "apps", slug))
        XCTAssertEqual(Sh.run(["git", "-C", Files.join(scratch, "apps", slug), "remote"]).out.trimmed, "")
        XCTAssertGreaterThan(try DB.one("SELECT COUNT(*) n FROM spans WHERE work_id=?", w)?["n"].int ?? 0, 0)
        setenv("GAME_STUDIO_HOME", real, 1)
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued", "the owner's database is untouched")
        XCTAssertEqual(Git.head(repo), head, "the owner's repo is untouched")
    }
}
