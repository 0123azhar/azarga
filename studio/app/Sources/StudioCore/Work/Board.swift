// Shared blackboard: what agents learned about an app's code, handed to the agents after them so they do not explore it again.
// Build, quick_fix, debug and QA results carry up to `board.max_notes` notes (`Schemas.note`); `Experts.dispatch` stores each
// (SwilChainMemory's Blackboard over the board table) with the git blob hash of its file, and a note is shown only while that file
// is byte-for-byte unchanged, so notes never go stale.
//   map        where something lives and what it does; shared with every later work item on the same app (when relevant)
//   ruled-out  a cause an agent checked and excluded; only within its own work item, and never shown to QA or the evidence audit,
//              which must stay independent of the builder's conclusions
// Notes are agents' claims, not studio checks: the prompt block says so. Only fresh sessions get the block (a continued session
// already holds what it learned). Bounded: `board.max_entries` per app, `board.keep_days`; `studio board` lists and forgets notes.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainMemory
import Foundation

public enum Board {
    static let readers: Set<String> = ["plan", "build", "quick_fix", "debug", "qa", "audit"]
    static let independent: Set<String> = ["qa", "audit"]          // get map notes only

    /// Keep the notes of one agent result in a git working tree (SwilChainMemory's Blackboard, `Wiring.board`). Returns how many were stored.
    @discardableResult
    static func record(_ workId: Int, project: String, node: String, provider: String, cwd: String, _ notes: JSON) -> Int {
        guard Components.isOn("board"), !cwd.isEmpty, Files.exists(Files.join(cwd, ".git")) else { return 0 }
        let stored = Wiring.board.record(run: workId, scope: project, author: node, backend: provider, root: cwd, notes)
        if stored > 0 { Activity.append(workId, "📌 \(node) left \(stored) note(s) on the board") }
        return stored
    }

    /// Git blob hash of each file as it is in the working tree now (one git call); missing files are left out.
    static func hashes(_ cwd: String, _ files: [String]) -> [String: String] { Wiring.board.hasher.hashes(root: cwd, files) }

    /// Prompt block of notes this agent may use, or "" (none, `board.k` = 0, the board component off, or a node that does not read the board).
    /// Notes from this work item come first; other work items' map notes only when they share words with the task.
    static func forPrompt(_ workId: Int, project: String, node: String, cwd: String, query: String) -> String {
        guard Components.isOn("board"), readers.contains(node) else { return "" }
        let notes = Wiring.board.recall(run: workId, scope: project, root: cwd, query: query, sharedOnly: independent.contains(node))
        guard !notes.isEmpty else { return "" }
        Activity.append(workId, "📌 \(node) given \(notes.count) board note(s) from earlier agents")
        return "BOARD: notes earlier agents left about this code; each file is unchanged since. They are claims, not checks: use them to "
            + "skip re-reading, and verify a ruled-out cause before relying on it.\n" + notes.map(\.line).joined() + "\n"
    }

    public static func list(_ project: String? = nil, work: Int? = nil, limit: Int = 50) throws -> [JSON] {
        try DB.q("SELECT id, ts, project, work_id, node, provider, kind, file, lines, text FROM board WHERE (? IS NULL OR project=?) "
                 + "AND (? IS NULL OR work_id=?) ORDER BY id DESC LIMIT ?", project, project, work, work, limit)
    }

    public static func forget(_ id: Int) throws {
        guard try DB.x("DELETE FROM board WHERE id=?", id).changes > 0 else { throw StudioError.value("no board note \(id)") }
        try DB.audit("board.forgotten", ref: "board:\(id)")
    }
}

/// The board table in studio.db (project = scope, work_id = run, node = author, provider = backend).
struct StudioBoardStore: SyncNoteStore {
    func save(_ notes: [BoardNote], shared: Set<String>, keepDays: Int, maxEntries: Int) throws {
        try DB.tx {
            for n in notes {
                if shared.contains(n.kind) { try DB.x("DELETE FROM board WHERE project=? AND kind=? AND file=? AND lines=?", n.scope, n.kind, n.file, n.lines) }
                else { try DB.x("DELETE FROM board WHERE work_id=? AND kind=? AND file=? AND text=?", n.run, n.kind, n.file, n.text) }
                try DB.x("INSERT INTO board(ts,project,work_id,node,provider,kind,file,lines,blob,text) VALUES(?,?,?,?,?,?,?,?,?,?)",
                         n.ts, n.scope, n.run, n.author, n.backend, n.kind, n.file, n.lines, n.blob, n.text)
            }
            try DB.x("DELETE FROM board WHERE ts<?", now() - Double(keepDays) * 86400)
            for scope in Set(notes.map(\.scope)).sorted() {
                try DB.x("DELETE FROM board WHERE project=? AND id NOT IN (SELECT id FROM board WHERE project=? ORDER BY id DESC LIMIT ?)",
                         scope, scope, maxEntries)
            }
        }
    }

    func notes(scope: String, run: Int, shared: Set<String>, limit: Int) throws -> [BoardNote] {
        let kinds = shared.sorted()
        let inKinds = kinds.isEmpty ? "0" : "kind IN (" + kinds.map { _ in "?" }.joined(separator: ",") + ")"
        return try DB.q("SELECT * FROM board WHERE project=? AND (\(inKinds) OR work_id=?) ORDER BY id DESC LIMIT ?",
                        args: [scope as JSONable?] + kinds.map { $0 as JSONable? } + [run, limit]).map {
            BoardNote(id: $0["id"].int, ts: $0["ts"].dbl, scope: $0["project"].s, run: $0["work_id"].int, author: $0["node"].s,
                      backend: $0["provider"].s, kind: $0["kind"].s, file: $0["file"].s, lines: $0["lines"].s, blob: $0["blob"].s, text: $0["text"].s)
        }
    }
}

// async main API
extension StudioBoardStore {
    func save(_ notes: [BoardNote], shared: Set<String>, keepDays: Int, maxEntries: Int) async throws {
        try await Blocking.run { try self.save(notes, shared: shared, keepDays: keepDays, maxEntries: maxEntries) }
    }

    func notes(scope: String, run: Int, shared: Set<String>, limit: Int) async throws -> [BoardNote] {
        try await Blocking.run { try self.notes(scope: scope, run: run, shared: shared, limit: limit) }
    }
}
