// The studio's corpus over SwilChainRAG's SQLiteRetriever (`Wiring.rag`): project scopes built from each repo's tracked files and studio
// records, a shared corpus of approved sources, and the guide's `studio` scope. Keyword search (SQLite FTS5, BM25) always runs; when an
// embedding model is installed (see Embed.swift) its cosine ranking is fused with the keyword ranking.
//
// A search can only see the caller's project scope and, optionally, `shared`. Retrieved text is returned as data with its provenance.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainRAG
import Foundation

public enum Rag {
    static let excludePath = SecretPathFilter.standard
    static let injection = InjectionFilter.standard
    static let stop = FTS5KeywordRetriever.stopWords
    static let maxFile = 200_000

    /// Kind of project knowledge a tracked file holds, or nil to skip it.
    static func classify(_ path: String) -> String? {
        let low = path.lowercased()
        if excludePath.test(path) || ("/" + low).contains("/build/") || low.hasPrefix(".game/") || low.hasPrefix(".git/") { return nil }
        if low.hasSuffix(".md") {
            let table: [([String], String)] = [(["research", "market"], "research"), (["decision", "adr"], "decision"),
                                               (["release", "changelog", "store/"], "release-notes"), (["qa", "playtest", "test", "failure"], "test-evidence")]
            for (words, kind) in table where words.contains(where: { low.contains($0) }) { return kind }
            return "requirements"
        }
        if low.hasSuffix(".swift") || low.hasSuffix(".gd") { return "code" }
        if low.hasPrefix("store/"), low.hasSuffix(".json") || low.hasSuffix(".txt") { return "release-notes" }
        return nil
    }

    static func chunks(_ text: String, _ title: String, maxChars: Int = 1100) -> [String] { MarkdownChunker(maxChars: maxChars).chunks(text, title: title) }

    /// Add or update one document. Returns 'added', 'updated', 'unchanged' or 'excluded: <why>'.
    @discardableResult
    public static func ingestText(_ scope: String, _ source: String, _ text: String, _ kind: String, title: String = "", revision: String = "",
                                  sdk: String = "", ttlDays: Double? = nil) throws -> String {
        try Wiring.rag.upsert(scope: scope, source: source, text: text, kind: kind, title: title, revision: revision, sdk: sdk, ttlDays: ttlDays).description
    }

    /// Remove a document's passages and their vectors.
    static func dropChunks(_ docId: Int) throws { try Wiring.rag.dropPassages(docId: docId) }

    /// Store a vector for each passage. Does nothing without an embedding model; a passage that fails stays keyword-only.
    static func embed(_ passages: [(chunk: Int, text: String)]) { Wiring.rag.embed(passages.map { ($0.chunk, $0.text) }) }

    /// Embed passages that have no vector from the current model (indexed before the model was installed, or the model changed).
    @discardableResult
    public static func embedPending(limit: Int = 200_000) throws -> Int { try Wiring.rag.embedPending(limit: limit) }

    /// Index a product repo's tracked docs and code, plus its failures and test evidence from the studio database. Every work item starts with
    /// this, so its specialists look up the app as it is. Only what changed is indexed again.
    public static func ingestProject(_ slug: String) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown project \(slug)") }
        let scope = "project:\(slug)", root = p["workdir"].s, files = Git.names(root, "ls-files")
        // An app whose files cannot be read now (its disk is not connected, macOS refuses it) keeps the index it has.
        guard !files.isEmpty else { return ["skipped": J(AppFolder.trouble(p)?.why ?? "\(root) has no files in git.")] }
        let rev = Git.head(root)
        var seen = Set<String>(), counts: [String: Int] = [:]
        for rel in files {
            let f = Files.join(root, rel)
            guard let kind = classify(rel), Files.exists(f), !Files.isDir(f), Files.size(f) <= maxFile, let text = Files.read(f) else { continue }
            let r = try ingestText(scope, rel, text, kind, title: rel, revision: rev)
            seen.insert(rel)
            counts[String(r.split(separator: ":").first ?? ""), default: 0] += 1
        }
        for fl in try DB.q("SELECT * FROM failures WHERE project=?", slug) {
            let src = "studio:failure:\(fl["id"].int)"
            try ingestText(scope, src, "# Failure in \(fl["check_name"].s)\n\nSymptoms: \(fl["symptoms"].s)\n\nAttempts: \(fl["attempts"].s)\n\n"
                + "Verification: \(fl["verification"].s)\n\nNext action: \(fl["next_action"].s)\n\nState: \(fl["state"].s)", "failure", title: src, revision: rev)
            seen.insert(src)
        }
        for ev in try DB.q("SELECT * FROM evidence WHERE project=? ORDER BY id DESC LIMIT 200", slug) {
            let src = "studio:evidence:\(ev["id"].int)"
            try ingestText(scope, src, "# Test evidence: \(ev["check_name"].s) on \(ev["target"].s)\n\nKind: \(ev["kind"].s). Result: \(ev["result"].s). "
                + "SDK \(ev["sdk"].s), OS \(ev["os"].s), device \(ev["device"].s), commit \(ev["commit_sha"].s).\n\n\(ev["summary"].s)",
                "test-evidence", title: src, revision: firstNonEmpty(ev["commit_sha"].s, rev), sdk: ev["sdk"].s)
            seen.insert(src)
        }
        var removed = 0
        // Remove what no longer exists. The app's lessons are in the same scope, but come from fixed failures (`Lessons`), not from its files.
        for d in try DB.q("SELECT id, source FROM rag_docs WHERE scope=? AND kind<>'lesson'", scope) where !seen.contains(d["source"].s) {
            try dropChunks(d["id"].int)
            try DB.x("DELETE FROM rag_docs WHERE id=?", d["id"])
            removed += 1
        }
        counts["removed"] = removed
        return J(counts)
    }

    /// Fetch a page of an approved site (`rag.approved_domains`) into the shared sources, with its retrieval date and expiry.
    static func ingestURL(_ url: String, from site: WebDocumentLoader = Wiring.webSources) throws -> String {
        switch try site.load(url) {
        case .excluded(let why): return "excluded: \(why)"
        case .document(let title, let text):
            return try ingestText("shared", url, text, "apple-doc", title: title.cut(120), ttlDays: Config.get("rag.web_ttl_days").dbl)
        }
    }

    /// Re-index project scopes and mark expired web sources stale. Returns counts per scope, or why an app was `skipped`.
    public static func refresh(_ scope: String? = nil) throws -> JSON {
        var out: JSON = [:]
        for p in try DB.q("SELECT slug FROM projects WHERE state<>'deleted'") where scope == nil || scope == "project:\(p["slug"].s)" {
            out["project:\(p["slug"].s)"] = try ingestProject(p["slug"].s)
        }
        if scope == nil || scope == "shared" {
            out["shared"] = ["marked_stale": .int(try Wiring.rag.markExpired(scope: "shared"))]
        }
        if scope == nil || scope == Guide.scope { out[Guide.scope] = try Guide.sync(force: scope != nil)["counts"] }
        if let scope = scope, out[scope].isNull { throw StudioError.value("no scope \(scope) (shared, studio or project:<slug>)") }
        if let e = Embed.current { out["semantic"] = ["model": J(e.id), "embedded": .int(try embedPending())] }
        return out
    }

    /// Top passages for a query inside one project scope (plus `shared`). The scope is mandatory and never widened.
    /// With an embedding model the keyword and cosine rankings are fused (reciprocal rank fusion); `semantic: false` keeps keywords only.
    public static func search(_ scope: String, _ query: String, k: Int = 5, kinds: [String] = [], includeShared: Bool = true,
                              includeStale: Bool = false, semantic: Bool = true) throws -> [JSON] {
        try documents(scope, query, k: k, kinds: kinds, includeShared: includeShared, includeStale: includeStale, semantic: semantic).map(\.json)
    }

    static func documents(_ scope: String, _ query: String, k: Int, kinds: [String] = [], includeShared: Bool = true, includeStale: Bool = false,
                          semantic: Bool = true) throws -> [Document] {
        guard scope == "shared" || scope == Guide.scope || scope.hasPrefix("project:") else { throw StudioError.value("scope must be 'shared', 'studio' or 'project:<slug>'") }
        let scopes = [scope] + (includeShared && scope != "shared" ? ["shared"] : [])
        return try Wiring.rag.search(RetrievalQuery(text: query, scopes: scopes, k: k, kinds: kinds, includeStale: includeStale, semantic: semantic))
    }

    /// Extractive, source-backed answer: the best passages with their provenance. No model call.
    public static func answer(_ scope: String, _ query: String, k: Int = 4) throws -> JSON {
        RetrievalEval.answer(query: query, scope: scope, hits: try documents(scope, query, k: k))
    }

    /// Retrieval quality on labelled cases [{scope, query, expect}]: recall@k and MRR, where `expect` is a source substring.
    public static func evaluate(_ cases: [JSON], k: Int = 3, semantic: Bool = true) throws -> JSON {
        try RetrievalEval.evaluate(cases.map { ($0["query"].s, $0["expect"].s) }, k: k) { i in
            try documents(cases[i]["scope"].s, cases[i]["query"].s, k: k, semantic: semantic)
        }
    }
}
