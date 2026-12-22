// The composition root: the only place where framework objects meet Config and DB (studio/FRAMEWORK.md). Each facade (DB, Spans, …)
// forwards to one instance built here.
import Foundation

enum Wiring {
    /// studio.db. The path is read on every connection, because tests switch GAME_STUDIO_HOME for each test.
    static let store = SQLiteDatabase(path: { Config.dbPath() }, prepare: { try DB.prepare($0) })
    /// Spans over the spans table of `store`.
    static let tracer = SQLiteTracer(db: store, key: "studio.spans")
    /// Workflow checkpoints in the `wf` table of `store`: the next step and the state after the last one, per work item.
    static let checkpointer = SQLiteCheckpointer(db: store)
    /// Binaries, settings, quota and hooks for the agent backends (Providers.swift).
    static let backendHost = StudioBackendHost()
    /// The agent terminal's sandbox over the `terminal.*` settings; the studio's own data is unreadable.
    static let sandbox = Sandbox(policy: {
        let on = Config.get("terminal.sandbox")
        return SandboxPolicy(enabled: on.isNull || on.truthy, network: Config.get("terminal.network").truthy,
                             writeDirs: Config.get("terminal.write_dirs").strings, readDenied: [Config.gsHome()])
    })
    /// Web tools through the `AgentWeb.fetcher` test hook and the `web.search_url` setting.
    static let web = WebTools(fetch: { try AgentWeb.fetcher($0) }, searchURL: { Config.get("web.search_url").str ?? "" })
    /// The semantic search model: the first installed model directory, unless `rag.semantic` is off.
    static let embedder = EmbedderLoader(dirs: { Embed.modelDirs() }, enabled: { Config.get("rag.semantic") != .bool(false) })
    /// The knowledge index in `store`: secret files and `rag.employer_terms` stay out, credential-looking passages are never indexed,
    /// injection text is flagged, and exclusions go to the audit chain as `rag.excluded`.
    static let rag = SQLiteRetriever(db: store, embedder: { Embed.current }, minSimilarity: { Config.get("rag.min_similarity").dbl },
                                     filters: FilterChain([SecretPathFilter(), TermFilter(terms: { Config.get("rag.employer_terms").strings }, reason: "employer material"),
                                                           SecretValueFilter(), InjectionFilter()]),
                                     auditor: StudioAuditor(), auditActor: "studio")
    /// Approved primary sources (`rag.approved_domains`) for the shared corpus.
    static let webSources = WebDocumentLoader(approvedDomains: { Config.get("rag.approved_domains").strings }, userAgent: "studio-rag/0.2")
    /// Studio agent conversations: kv `agent.<channel>`, the newest 60 turns, a backend session resumable for 30 minutes.
    static let conversations = KVConversationMemory(store: store, prefix: "agent.", limit: StudioAgent.maxHistory, sessionTTL: StudioAgent.sessionTTL)
    /// Lessons in the knowledge index: a project's own and the shared ones, ranked by their track record (Lessons.byMerit).
    static let lessons = RetrieverMemory(index: rag, kind: "lesson", scopes: { [$0] + ($0 == "shared" ? [] : ["shared"]) }, rank: { Lessons.byMerit($0) },
                                         clean: { $0.replacingOccurrences(of: "[lesson]\n", with: "") })
    /// The agents' board in the `board` table over the `board.*` settings; secret paths and injection text are never kept.
    static let board = Blackboard(store: StudioBoardStore(), limits: {
        let b = Config.get("board")
        return Blackboard.Limits(maxNotes: b["max_notes"].int, maxEntries: b["max_entries"].int, keepDays: b["keep_days"].int, k: b["k"].int, maxChars: b["max_chars"].int)
    }, pathAllowed: { !Rag.excludePath.test($0) }, textAllowed: { !Rag.injection.test($0) }, redact: { DB.redact($0) }, stopWords: Rag.stop)
    /// A2A tasks in kv `a2a`: at most 100, finished ones for 7 days.
    static let a2aTasks = KVTaskStore(store: store, key: A2A.key, retention: A2ARetention(maxTasks: A2A.maxTasks, keepFor: A2A.keepFor))
    /// The studio's A2A server: the Studio agent on channel "a2a", owner tools in data parts (OwnerMCP per request), audit as "remote".
    static let a2a = makeA2A(store: a2aTasks)
    static func makeA2A(store: any A2ATaskStore) -> A2AServer {
        A2AServer(card: A2A.studioCard, agent: StudioAgentActor(channel: "a2a"), store: store,
                               limits: .init(maxWaiting: A2A.maxWaiting, maxText: A2A.maxText), texts: A2A.texts,
                               auditor: StudioAuditor(), auditActor: "remote", waitCap: { A2A.waitCap }, label: "studio-a2a")
    }
}
