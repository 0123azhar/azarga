// aimem: two-way memory sync (create, update, delete, merge), the Codex native-memory audit and the hook install.
@_spi(Internal) import SwilChainCore
import Foundation
import SQLite3
@testable import StudioCore
import XCTest

final class AIMemTests: Base {
    private var saved: [String: String?] = [:]
    var shared = "", claudeDir = "", codexDir = "", smem = "", cmem = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        shared = Files.join(tmp, "shared"); claudeDir = Files.join(tmp, "claude"); codexDir = Files.join(tmp, "codex")
        for (k, v) in ["HOME": tmp, "AIMEM_HOME": shared, "CLAUDE_CONFIG_DIR": claudeDir, "CODEX_HOME": codexDir, "AIMEM_NO_LAUNCHD": "1"] {
            saved[k] = env(k)
            setenv(k, v, 1)
        }
        smem = Files.join(shared, "projects", "-tmp-project")
        cmem = Files.join(claudeDir, "projects", "-tmp-project", "memory")
    }

    override func tearDownWithError() throws {
        for (k, v) in saved { if let v { setenv(k, v, 1) } else { unsetenv(k) } }
        try super.tearDownWithError()
    }

    func put(_ p: String, _ s: String) throws { try AIMem.write(p, Data(s.utf8)) }

    func testMemoryCreateUpdateAndDeleteFlowBothWays() throws {
        let s = Files.join(smem, "fact.md"), c = Files.join(cmem, "fact.md")
        try put(s, "from Codex\n"); AIMem.sync()
        XCTAssertEqual(Files.read(c), "from Codex\n")
        try put(c, "updated by Claude\n"); AIMem.sync()
        XCTAssertEqual(Files.read(s), "updated by Claude\n")
        try FileManager.default.removeItem(atPath: s); AIMem.sync()
        XCTAssertFalse(Files.exists(c))
        try put(c, "recreated by Claude\n"); AIMem.sync()
        XCTAssertEqual(Files.read(s), "recreated by Claude\n")
        try FileManager.default.removeItem(atPath: c); AIMem.sync()
        XCTAssertFalse(Files.exists(s))
    }

    func testConcurrentEditsAreMerged() throws {
        let s = Files.join(smem, "fact.md"), c = Files.join(cmem, "fact.md")
        try put(s, "base\n"); AIMem.sync()
        try put(s, "base\nCodex addition\n")
        try put(c, "Claude addition\nbase\n")
        AIMem.sync()
        XCTAssertEqual(Files.read(s), Files.read(c))
        XCTAssertTrue(Files.read(s)!.contains("Codex addition") && Files.read(s)!.contains("Claude addition"))
    }

    func testGlobalRulesRestoredNotDeletedAndGeneratedSkillsSkipped() throws {
        try put(Files.join(claudeDir, "CLAUDE.md"), "rules\n"); AIMem.sync()
        XCTAssertEqual(Files.read(Files.join(codexDir, "AGENTS.md")), "rules\n")
        try FileManager.default.removeItem(atPath: Files.join(codexDir, "AGENTS.md")); AIMem.sync()
        XCTAssertEqual(Files.read(Files.join(codexDir, "AGENTS.md")), "rules\n")
        try put(Files.join(tmp, ".agents", "skills", "gs-next", "SKILL.md"), "generated")
        try put(Files.join(tmp, ".agents", "skills", "mine", "SKILL.md"), "mine")
        AIMem.sync()
        XCTAssertEqual(Files.read(Files.join(claudeDir, "skills", "mine", "SKILL.md")), "mine")
        XCTAssertFalse(Files.exists(Files.join(claudeDir, "skills", "gs-next")))
    }

    func testCheckDetectsCodexNativeMemory() throws {
        try Files.mkdir(codexDir)
        var h: OpaquePointer?
        XCTAssertEqual(sqlite3_open(Files.join(codexDir, "memories_1.sqlite"), &h), SQLITE_OK)
        defer { sqlite3_close(h) }
        for sql in ["PRAGMA journal_mode=WAL", "PRAGMA wal_autocheckpoint=0", "CREATE TABLE stage1_outputs (raw_memory TEXT NOT NULL)",
                    "INSERT INTO stage1_outputs VALUES ('stranded')"] { XCTAssertEqual(sqlite3_exec(h, sql, nil, nil, nil), SQLITE_OK) }
        let r = AIMem.check()
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.rows.contains { $0.contains("Codex native memory: 1 item(s) outside the shared store") }, "\(r.rows)")
    }

    func testCheckDoesNotCallUnreadableNativeMemoryEmpty() throws {
        try put(Files.join(codexDir, "memories_1.sqlite"), "not a database")
        let r = AIMem.check()
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.rows.contains { $0.contains("Codex native memory: audit unavailable") })
    }

    func testInstallReplacesOldHooksAndRemovesPythonCopy() throws {
        try put(Files.join(codexDir, "hooks.json"), #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"python3 /old/aimem.py context"},"#
                + #"{"type":"command","command":"python3 /older/aimem.py context"},{"type":"command","command":"keep me"}]}]}}"#)
        try put(Files.join(shared, "bin", "aimem.py"), "old")
        let r = try AIMem.install()
        XCTAssertTrue(r.ok, r.head)
        let text = Files.read(Files.join(codexDir, "hooks.json")) ?? ""
        XCTAssertEqual(text.components(separatedBy: "aimem context").count - 1, 1, text)
        XCTAssertFalse(text.contains("aimem.py"))
        XCTAssertTrue(text.contains("keep me"))
        XCTAssertFalse(Files.exists(Files.join(shared, "bin")))
        XCTAssertTrue(Files.read(Files.join(claudeDir, "CLAUDE.md"))!.contains("## Shared memory"))
        XCTAssertTrue(Files.exists(AIMem.plist))
        _ = try AIMem.install()                                         // idempotent
        XCTAssertEqual((Files.read(Files.join(codexDir, "hooks.json")) ?? "").components(separatedBy: "aimem context").count - 1, 1)
        XCTAssertTrue(try AIMem.uninstall().contains("removed"))
        XCTAssertFalse((Files.read(Files.join(codexDir, "hooks.json")) ?? "").contains("aimem"))
        XCTAssertTrue((Files.read(Files.join(codexDir, "hooks.json")) ?? "").contains("keep me"))
    }

    func testContextFindsProjectMemoryAndWrapsHookEvent() throws {
        let proj = Files.join(tmp, "proj", "sub")
        try Files.mkdir(proj)
        let k = AIMem.key(Files.join(tmp, "proj"))
        try put(Files.join(shared, "projects", k, "MEMORY.md"), "- [A](a.md) — fact\n")
        let plain = AIMem.context([:], cwd: proj)
        XCTAssertTrue(plain.contains(k) && plain.contains("- [A](a.md)"), plain)
        let hook = AIMem.context(["hook_event_name": "SessionStart", "cwd": proj], cwd: "/")
        let j = try JSONSerialization.jsonObject(with: Data(hook.utf8)) as? [String: Any]
        XCTAssertTrue(((j?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String)?.contains("- [A](a.md)") ?? false)
        XCTAssertEqual(AIMem.key("/a b/ü.c"), "-a-b---c")
    }

    func testUnparsableCodexHooksFileIsNeverOverwritten() throws {
        let f = Files.join(codexDir, "hooks.json")
        let mine = "{\"hooks\": {\"SessionStart\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"my-hook\"}]}]\n"
        try put(f, mine)                                          // half-saved edit (no closing brace): not JSON, but the user's hooks
        XCTAssertThrowsError(try AIMem.installHook("/Applications/Game Studio.app/Contents/MacOS/studio"))
        XCTAssertThrowsError(try AIMem.uninstall())
        XCTAssertEqual(Files.read(f), mine)
    }
}
