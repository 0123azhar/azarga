# SwilChain: migration plan for `studio/app`

This plan splits the generic agent machinery in `Sources/StudioCore` into **SwilChain**, a protocol-based Swift agent framework in the
LangChain style (LLM, agent backends, tools, MCP, RAG, memory, tracing, graphs, A2A). Each concept gets its own SwiftPM target, and every
piece sits behind a protocol so it can be swapped. StudioCore keeps everything studio-specific and becomes the framework's first user.

**The migration is complete (step 14c).** SwilChain is the public repo `0123azhar/swilchain-public` (package identity `swilchain-public`); Studio pins its release in
`studio/app/Package.resolved`. Framework work now happens in that repo.
Use the [step checklist](#step-checklist) for prompt numbers and scope. Earlier branch names retain their historical numbers.
This file is a developer document. It is not a manual, so it never goes into `docs/studio/` or the app bundle.

## Decisions

1. **Name:** SwilChain. Targets are `SwilChain<Concept>`, and the error type is `SwilError`.
2. **Every global becomes an injected instance.** Framework types are instances that take their dependencies in `init`, typed as protocols
   where a swap makes sense. Framework targets hold no stored `static var` and no `nonisolated(unsafe)`. Only immutable `static let`
   constants are allowed.
3. **Facades keep call sites unchanged.** Today's static names in StudioCore (`DB`, `Spans`, `Rag`, `Embed`, `Seatbelt`, `AgentWeb`,
   `Providers`, `Workflow`, `A2A`, `Remote`) become thin facades over one default instance each. That instance is built in
   `StudioCore/Composition/Wiring.swift`, the composition root and the only place where framework objects meet `Config` and `DB`. Test hooks stay on the
   facades with their current names and types, for example `Embed.override`, `Providers.streamer`, `AgentWeb.fetcher`, `A2A.waitCap` and
   `Workflow.nodes`.
4. **Inject providers, not snapshots, wherever a value is read on every call today.** Examples are the DB path (tests switch
   `GAME_STUDIO_HOME` for each test) and config values (owner edits take effect at once). Use `() -> Settings` closures for these.
5. **Async framework, synchronous Studio facades.** Through step 10 the extracted protocols preserved their synchronous contracts.
   Step 11 makes framework operations awaitable. Studio keeps synchronous entry points and uses the sync protocol tiers where a
   transaction or span stack must stay on the calling thread. `Blocking.run` moves blocking work off the cooperative pool;
   `Blocking.wait` is for plain-thread callers. Async spans inherit their parent through a task-local value.
6. **RunSpec and RunResult move unchanged.** Their fields and meaning stay the same, and `Provider` becomes `AgentBackend` (with
   `typealias Provider = AgentBackend`). The studio-flavoured fields keep their names. Their generic meaning: `workId` is the run id,
   `project` is the scope, `node` is the step, `tier` is the cost tier, and `mcpRole` is the tool server the CLI is given.
7. **DDL travels with its component, verbatim.** Each store-backed component exposes `public static let ddl` holding the exact statements
   cut from `DB.schema`, and `DB.schema` concatenates them. A golden test (step 1) proves that the resulting `sqlite_master` is
   unchanged.
8. Step 4 declares `LLM` with a test fake. Optional step 12 adds HTTP conformers.
9. **About 3,700 of the 18,400 lines move into the framework (about 20%).** Everything else is studio policy and stays where it is.

## Rules (every step)

- **Behaviour-preserving.** No changes to the DB schema, the CLI (commands, flags, output), MCP tool names or schemas, or wire formats (MCP
  JSON-RPC, A2A, HTTP API, provider CLI arguments). Persisted keys stay the same (`a2a`, `agent.<channel>`, `sim`, `lesson_track`, …), as do
  audit event names (`mcp.call`, `rag.excluded`, …) and every error and FAIL text.
- **One step per session.** Create `fw/NN-name` from the previous completed step's tip. Use main when it contains that tip.
  Local stacked branches carry the migration between chats. PRs and merges remain the owner's call.
- **`@_exported import`.** `StudioCore/Composition/Exports.swift` re-exports every SwilChain target, so `import StudioCore` (in `studio`, `StudioApp`
  and the tests) keeps seeing every public symbol.
- **`@_spi(Internal) public`** for internals shared across modules (since step 14, `package` access cannot cross into Studio's package).
  Each file that uses them imports with `@_spi(Internal) import SwilChain<X>`; SPI is per file and stays out of the public API and DocC. Preserve existing assertions and goldens across target moves.
- **Framework targets never read `~/.game-studio`.** All config is injected, and framework targets never import StudioCore.
  `FrameworkRulesTests` (step 1) enforces this.
- **Persisted data keeps its bounds and retention.** A component that persists data takes its limits as `init` parameters, with today's
  values as defaults, and the facade passes the configured values.
- **Green before commit.** Run `studio/app/check.sh local` (both packages), `studio/app/check.sh pinned` and `./build_app.sh`. Bump `version` in
  `plugins/game-studio/.claude-plugin/plugin.json`, tick the step below (noting any deviation in one line), then commit. Do not open or
  merge the PR; that is the owner's call.
- **Leave `CLI.swift`'s commands array alone.** It is at the type-checker's limit. `Guide.catalogue` is unaffected because no commands or
  tools are added.

## Initial target and dependency graph

```
SwilChainCore        Foundation, CryptoKit (system only)   JSON, utilities, SwilError, Redactor, OutputModel, all protocols
 ├─ SwilChainStore   + sqlite3                             SQLiteDatabase (KeyValueStore), SQLiteCheckpointer
 │   └─ SwilChainTrace                                     SQLiteTracer (Tracer)
 ├─ SwilChainEmbed   + CoreML, Accelerate                  CoreMLEmbedder, WordPiece, EmbedderLoader (Embedder)
 ├─ SwilChainRAG     + Store, Accelerate                   SQLiteRetriever (DocumentIndex), loaders, vector math
 ├─ SwilChainMemory                                        KVConversationMemory, RetrieverMemory (Memory), Blackboard (NoteStore)
 ├─ SwilChainTools                                         ToolRegistry, Sandbox, AgentTerm, TermScreen, Pty, AgentFiles, Workspace, WebTools
 ├─ SwilChainMCP     + Tools, HTTP                         MCPClient (stdio) + MCPRemoteTool, MCPToolServer (JSON-RPC over [Tool], stdio and HTTP)
 ├─ SwilChainBackends                                      ClaudeCode/Codex/Gemini/Retrying backends, CLIStream
 │   └─ SwilChainAgents                                    Agent, BackendAgent, ToolAgent, Router/RouterAgent, StateGraph, FairScheduler
 ├─ SwilChainHTTP    + Network, Security                   HTTPLLM, HTTPRequest/HTTPResponse, HTTPServer, HTTPListener
 └─ SwilChainA2A     + HTTP, Agents                        A2AServer (card, JSON-RPC, A2ATaskStore), A2AClient, A2ARemoteAgent/Tool
StudioCore  ← every SwilChain target (via Exports.swift)    studio, StudioApp, StudioCoreTests ← StudioCore
Examples ← SwilChain libraries
SwilChainTests ← Examples and SwilChain libraries
```

Every target depends on Core. Only Trace and RAG also depend on Store, and only MCP and A2A depend on HTTP (MCP also on Tools, for ToolRegistry).
Agents depends on Backends (BackendAgent), and A2A on Agents (the served `Agent`). Agents (StateGraph), Memory, RAG and A2A see
storage, embedders, retrievers and agents only through Core protocols, which keeps them swappable.

**Extraction dependencies** (the checklist sets the session order):
- Store is the hub: six of the eleven pieces read `DB`, so it comes right after Core.
- Agents (with StateGraph) follows Trace and Backends: the graph is about 40 lines once a Checkpointer and a Tracer exist.
- Embed comes before RAG, and RAG before Memory, because Lessons recall goes through a Retriever.
- Tools, MCP and Backends isolate their Studio configuration behind injected dependencies.
- HTTP comes before A2A. A2A needs `Agent`, the KV store and HTTP.

## Initial module map

Use this inventory for source locations and compatibility details. The checklist defines final scope and placement, including the generic parts of Board, Scheduler and Experts.

Globals named below: `DB` (SQLite through `Config.dbPath()`), `Cfg` (`Config.get`, `gsHome`, `home`, `findBin`, `toolkit`, `studioBin`),
`Spans`, `Embed.current/override`, `Activity.append` (per-work log), `Quota`, and static locks and queues.

### Files that move (fully or in part) into SwilChain

| File | Target | What moves | Globals touched → how they are injected |
|---|---|---|---|
| JSON.swift | Core | all | none (add `Sendable`) |
| Util.swift | Core | all; `StudioError` → `SwilError` (+ `public typealias StudioError = SwilError` in StudioCore) | none. `Box` → `package`. The module-qualified `StudioCore.environment()` calls (AgentTools.swift:70, Term.swift:488) become `SwilChainCore.environment()` |
| Schemas.swift | Core | `FieldType`, `Field`, `Model` (validate, strictSchema) as `OutputType`/`OutputField`/`OutputModel`, with typealiases `FieldType`/`Field`/`Model` in StudioCore | none. The concrete models (`Schemas.*`) stay in StudioCore |
| DB.swift | Store + Core | Store: `Conn`, bind/run, `q/one/x/tx`, `blobPut/blobScan`, `kvGet/kvSet` as `SQLiteDatabase`. Core: `secretKey/secretVal/redact` as `Redactor.standard` (`DB.redact` forwards) | `Config.dbPath()/home()` → `path: () -> String`, read on every `conn()` (mkdir of its parent). `Security.hardenHome()`, schema, ALTERs and the adaptive migration → `prepare: (SQLiteConnection) throws -> Void` (order kept). The thread-dictionary key becomes per instance. Schema, audit chain, leases and `project/work/workSet` stay in StudioCore |
| Spans.swift | Trace | open/close/with/push/pop/current, tool and retry child spans, workRoot, tree, workCost, costLine, stats, recentSwitches → `SQLiteTracer`, plus the `spans` DDL | `DB` → `SQLiteDatabase`. `DB.redact` → `Redactor`. `waiting()` (StudioError cases) → `SwilError.isSuspension`. The thread-local stack stays thread-local (per-instance key) |
| Workflow.swift | Agents + Store | the run loop (node lookup, route check, step spans, checkpoint after each step, save before rethrowing `.awaitingApproval`) → `StateGraph`. `save`/load of `wf` → `SQLiteCheckpointer` (Store, `wf` DDL) | `DB wf` → `Checkpointer`. `Spans.with` → `Tracer`. `static var nodes/routes` stay on the `Workflow` facade and are passed to each run. Entry and `feature_brief`, the root span, the `blocked` close, reopen/rerun and every node stay in StudioCore. Error texts stay identical (`unknown workflow step X`, `workflow route check: …`) |
| Embed.swift | Core + Embed + RAG | Core: `Embedder` protocol. Embed: `WordPiece`, `CoreMLEmbedder`, and the cache with its lock as `EmbedderLoader`. RAG: `dot`/`data` | `Config.gsHome()/models/embed` + `Bundle.main` → `dirs: () -> [String]`. `Config rag.semantic` → `enabled: () -> Bool`. The static cache and lock → instance members. `Embed.override`, `current` and `modelDirs` stay on the facade. SemanticTests uses `WordPiece`/`CoreMLEmbedder` → `package` or `@testable import SwilChainEmbed` |
| Rag.swift | RAG | chunks, ingestText, dropChunks, embed/embedPending, search (FTS5 + vector fusion), answer, evaluate, htmlText/doccText, ingestURL, shared-staleness refresh → `SQLiteRetriever`, plus the `rag_docs/rag_fts/rag_vec` DDL. `excludePath`/`injection` move as constants (facade forwards; Board uses them) | `DB` → `SQLiteDatabase`. `DB.audit("rag.excluded")` → `Auditor`. `DB.secretVal` → `Redactor`. `Cfg rag.{employer_terms, approved_domains, web_ttl_days, min_similarity}` → `settings: () -> RAGSettings`. `Embed.current` → `embedder: () -> Embedder?`. The scope rule (`shared`/`studio`/`project:`, `Guide.scope`) and its message are checked in the facade; the framework takes `scopes: [String]`. `classify`, `ingestProject` and the per-project loop in `refresh` stay |
| StudioAgent.swift | Memory | history and session storage → `KVConversationMemory` (key `agent.<channel>`, same JSON shape, keeps other keys, at most 60 turns, session TTL 1800 s) | `DB.kvGet/kvSet` → `KeyValueStore`. The system prompt, channels, direct mode and `runner` hook stay. `StudioAgentActor: Agent` (StudioCore) wraps `ask` for A2A |
| Lessons.swift | Memory | the generic part of `forPrompt`: top-k recall within a character budget, deduplicated, skipping injection-suspect hits, with an injected ranking → `RetrieverMemory` | `Rag.search` → `Retriever`. The merit ranking (`lesson_track`), the prompt text, `Activity` and tracking stay in Lessons |
| AgentTools.swift | Tools | `Seatbelt` → `Sandbox`; `AgentTerm`; `AgentFiles` (pure, moves as is); `AgentWeb` → `WebTools`. `OwnerFiles` stays | `Cfg terminal.{sandbox, network, write_dirs}` + `Config.gsHome()` (read-denied) → `policy: () -> SandboxPolicy`. `Activity.append(workId)` → `log: ((String) -> Void)?`. `DB.redact` → `Redactor`. `Cfg web.search_url` → `searchURL: () -> String`. `static var fetcher` → instance `fetch` (the facade keeps the static hook). StudioCore adds `convenience init(root:workId:)` so `AgentTerm(root:workId:)` stays valid |
| Term.swift | Tools | `TermCell`, `TermScreen`, `Pty` (as is) | none. `WorkTerminal` (`DB.work`, `Activity.path`, `gsHome/logs`) stays in StudioCore |
| StdioMCP.swift | MCP | all → `MCPClient` (`typealias StdioMCP = MCPClient`) | the hard-coded `clientInfo` name → init parameter (StudioCore passes `game-studio`). `init`, `transport` and `cache` become public. The bridges (GitHub, Xcode, VS Code) stay |
| MCPServer.swift | Core + MCP | Core: `Param` → `ToolParam`, `Tool` → `FunctionTool` (labels kept: `name:desc:params:schema:run:`), `bounded`, `schema`, `fmt`, `audited`, `anyInt`/`offset`/`coord`/`maxText`. MCP: `handle`, `serve`, `content`, annotations from `ToolHints` → `MCPToolServer` | inside MCPServer, `typealias Tool = FunctionTool` and `Param = ToolParam` (call sites and BoundsTests unchanged). Hints are built from today's name sets in StudioCore. `Presence.mark` → `onInitialize`, `Privacy.used` → `onImage`. `call` (audit `mcp.call`, Activity, redaction) stays. Roles, the tool catalogue, custom roles and agents, and `Presence` stay |
| OwnerMCP.swift | (uses MCP) | its duplicate `handle`/`serve` delegate to `MCPToolServer` | the owner tool catalogue and `call` stay in StudioCore |
| Providers.swift | Backends | RunSpec, RunResult, AgentBackend, Claude/Codex/Gemini, Retrying, Sim, CLIStream and shared error classification | StudioBackendHost supplies live settings, tools, activity, cancellation and process execution. RunObserver handles quota. Studio keeps auth, sign-out, provider selection, QA result shaping and the compatibility hooks. |
| Activity.swift | Backends | `summarize` (stream-json → readable line) → `StreamSummary.line` (`Activity.summarize` forwards) | `path`/`append` stay in StudioCore |
| Remote.swift | HTTP | `Request`/`Response` (+ `json/html/redirect`) → `HTTPRequest`/`HTTPResponse` (`Remote.Request/Response` typealiases), `query/form/esc/b64url`, `secureHeaders`, `serveConnection/reply` → `HTTPServer` | none of the moved parts touches `DB`/`Cfg`. OAuth pairing (`DB kv`), routes, `oauthError`, `apiCall`, cloudflared and `run` stay |
| A2A.swift | A2A | the card builder, JSON-RPC v1 and v0.3 aliases, the task store with prune, turn polling and the wire mapping → `A2AServer` | `DB.kvGet/kvSet("a2a")` → `KeyValueStore` (same key). The static `lock`, `worker` queue and `waitCap` → instance members (`A2A.waitCap` stays as a facade hook). Limits stay: 100 tasks, 7 days, 5 waiting, 20,000 characters, 90 s wait. The `StudioAgent` turn → `agent: any Agent`. `OwnerMCP` data parts → `tool: (String, JSON) -> String`. `Remote.client` → `authenticate`. The card's name, description and skills → an `A2ACard` value from StudioCore |

### Files that stay in StudioCore (studio-specific)

- **Projects and work:** Projects, Studio scheduling policy, Experts specialist selection and budgets, Workflow nodes, Verification, Proof,
  RepairBrief, Board and Lessons policy, Prefs, Learn, Adaptive, Suggest, Diagnose, Decide (`AppState`), Approvals, Notify, Activity log, Bench,
  Soak, Replay, RunDump, Diag
- **Models and quota:** Models, Quota, DirectUsage, Setup, Security, Config, the rest of DB (schema, audit chain, leases)
- **Apple, release and devices:** Apple, Simulator, DeviceRun, InfoPlistAudit, AppStoreConnect, Release, Restore, Sync, Git, SelfUpdateBatch
- **UI drive and privacy:** UIDrive, DesktopDrive, Privacy, ScreenIndicator, WorkTerminal
- **Surfaces:** CLI, OwnerMCP catalogue, MCPServer roles and catalogue, Remote OAuth and routes, ChatBot, StudioAgent, Guide, Connections,
  the GitHub, Xcode and VS Code bridges

The executables `studio` and `StudioApp` do not change.

## Protocol designs (Core and feature targets)

These sketches describe the extraction interfaces through step 10. Step 11 introduces the async protocols and synchronous compatibility tiers.

```swift
// Errors: same cases and texts as today's StudioError (typealiased in StudioCore).
public enum SwilError: Error, CustomStringConvertible {
    case cancelled, paused
    case blocked(String), waitForQuota(until: Double, reason: String), awaitingApproval(String)
    case approval(String), release(String), ambiguous(String), transport(String), value(String), runtime(String)
    public var description: String { get }
    /// A stop that is not a failure: the run continues later (approval, quota reset, pause). Spans close ok with "waiting: ".
    public var isSuspension: Bool { get }   // .awaitingApproval, .waitForQuota, .paused
}

// Storage seams
public protocol KeyValueStore { func get(_ key: String) throws -> JSON; func set(_ key: String, _ value: JSON) throws }  // .null = missing
public protocol Auditor {
    func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) throws
}
public struct Redactor { public static let standard: Redactor   // today's DB.secretKey / DB.secretVal
    public func redact(_ s: String) -> String; public func redact(_ v: JSON, key: String) -> JSON; public func looksSecret(_ s: String) -> Bool }

// LLM: one completion. Declared only; HTTP implementations are optional in step 12.
public struct ToolCall: Sendable { public var id: String; public var name: String; public var arguments: JSON }
public enum ContentPart: Sendable { case text(String), image(data: Data, mimeType: String), json(JSON) }
public struct Message: Sendable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public var role: Role; public var content: [ContentPart]; public var toolCalls: [ToolCall] = []; public var toolCallId: String?
}
public struct ToolSpec: Sendable { public var name: String; public var description: String; public var inputSchema: JSONSchema }
public enum ToolChoice: Sendable { case auto, none, required, tool(String) }
public struct CompletionRequest: Sendable {
    public var messages: [Message]; public var tools: [ToolSpec] = []; public var toolChoice: ToolChoice = .auto
    public var model: String?; public var effort: String?; public var maxTokens: Int?; public var temperature: Double?
    public var outputSchema: JSONSchema?; public var stop: [String] = []
}
public struct Usage: Sendable { public var input = 0, cached = 0, output = 0; public var costUsd: Double? }
public enum StopReason: Sendable { case endTurn, toolUse, maxTokens, stopSequence, refusal, other(String) }
public struct Completion: Sendable { public var message: Message; public var stopReason: StopReason; public var usage: Usage; public var model: String }
public enum CompletionEvent: Sendable {
    case textDelta(String), toolCallDelta(id: String, name: String?, argumentsFragment: String), usage(Usage), done(Completion)
}
public protocol LLM: Sendable {
    var id: String { get }                                                   // "provider:model"
    func complete(_ request: CompletionRequest) async throws -> Completion
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error>  // default: wraps complete
}

// SwilChainBackends.AgentBackend: today's Provider, one whole headless CLI agent turn (tools, MCP, session resume inside the CLI).
// RunSpec / RunResult move here field for field (prompt, cwd, role, project, workId, node, system, outSchema, tier, model,
// effort, tools, mcpRole, resumeId, timeoutS, name, persist / ok, provider, model, text, data, sessionId, usage, retries,
// tools, costUsd, durationS, throttled, resetsAt, needsAuth, error). Unknown or missing output is a failed run, never a success.
public protocol AgentBackend {
    var name: String { get }
    func run(_ spec: RunSpec, onSession: ((String) -> Void)?) throws -> RunResult
}

// Tools. FunctionTool keeps MCPServer.Tool's labels; the schema and bounds code is today's MCPServer.schema / bounded.
public struct ToolParam: Sendable {
    public let name: String, type: String                   // "string" | "integer" | "number" | "boolean" | "array" (of strings)
    public var required = true
    public var range: ClosedRange<Int>? = nil                 // integers are clamped into it at dispatch (BoundsTests)
    public var maxLength: Int? = nil                          // strings above it (default 1_000_000) are refused
    public init(name: String, type: String, required: Bool = true, range: ClosedRange<Int>? = nil, maxLength: Int? = nil)
}
public struct JSONSchema: Equatable, Sendable {
    public let json: JSON
    public init(raw: JSON)                                    // passed through as is (bridged MCP tools)
    public static func object(_ params: [ToolParam]) -> JSONSchema   // exactly today's wire shape: type only, arrays of strings
    public var required: [String] { get }
}
public struct ToolHints: Sendable { public var readOnly = false, destructive = false, openWorld = false; public var json: JSON { get } }
public protocol Tool {
    var name: String { get }
    var description: String { get }
    var params: [ToolParam] { get }                           // drive bounds; empty for raw-schema tools
    var inputSchema: JSONSchema { get }
    var hints: ToolHints { get }
    /// Sentinel text: first line "OK: …" or "FAIL: …". What a tool reports itself stays within 20 lines; text that it passes on, such
    /// as a server's answer, comes whole (since 0.4.2). Throws only for unusable arguments.
    func call(_ args: JSON) throws -> String
}
public struct FunctionTool: Tool {
    public init(name: String, desc: String, params: [ToolParam], schema: JSON? = nil, hints: ToolHints = .init(),
                run: @escaping (JSON) throws -> String)
}
public enum ToolDispatch {                                    // today's MCPServer statics; MCPServer forwards to them
    public static func missing(_ t: Tool, _ args: JSON) -> String?
    public static func bounded(_ t: Tool, _ args: JSON) throws -> JSON
    public static func fmt(_ ok: Bool, _ head: String, _ data: JSON?) -> String
    public static func audited(_ args: JSON, cap: Int = 4096, redactor: Redactor = .standard) -> JSON
    public static let anyInt: ClosedRange<Int>, offset: ClosedRange<Int>, coord: ClosedRange<Int>, maxText: Int
}

// Typed outputs (from Schemas.swift; typealiased in StudioCore as FieldType / Field / Model).
public indirect enum OutputType { case str, bool, lit([String]), list(OutputType), model(OutputModel) }
public struct OutputField { public init(_ name: String, _ type: OutputType, _ desc: String? = nil, fallback: JSON? = nil) }
public struct OutputModel {
    public init(_ name: String, _ fields: [OutputField], doc: String? = nil)
    public func strictSchema() -> JSON
    public func validate(_ data: JSON?, path: String = "") throws -> JSON
}

// Retrieval
public struct Document: Sendable {
    public var id: Int; public var text: String
    public var source: String, scope: String, kind: String, title: String, revision: String, sdk: String
    public var retrieved: Double?, expires: Double?; public var stale: Bool
    public var score: Double; public var similarity: Double?; public var injectionSuspect: Bool
    public var json: JSON { get }                             // today's Rag.search hit object, key for key
}
public struct RetrievalQuery: Sendable {
    public var text: String; public var scopes: [String]; public var k = 5; public var kinds: [String] = []
    public var includeStale = false; public var semantic = true
}
public protocol Retriever { func search(_ q: RetrievalQuery) throws -> [Document] }
public protocol DocumentIndex: Retriever {
    @discardableResult
    func ingest(scope: String, source: String, text: String, kind: String, title: String, revision: String, sdk: String,
                ttlDays: Double?) throws -> Int?           // doc id; nil when excluded (blocked or secret)
    func remove(docId: Int) throws
}
public protocol Embedder {                                    // moved unchanged
    var id: String { get }                                    // stored with every vector; other ids are re-embedded
    func embed(_ text: String, query: Bool) -> [Float]?       // unit length, or nil
}

// Memory
public struct MemoryItem: Sendable {
    public var id: String; public var scope: String; public var kind: String; public var text: String
    public var score: Double = 0; public var metadata: JSON = [:]
}
public protocol Memory {
    @discardableResult func remember(_ item: MemoryItem) throws -> String
    /// Best first, at most k items and maxChars of text in total.
    func recall(_ query: String, scope: String, k: Int, maxChars: Int) throws -> [MemoryItem]
    func forget(_ id: String) throws
}
public struct ChatTurn: Sendable { public var role: String; public var text: String; public var at: Double }
public protocol ConversationMemory {
    func history(_ thread: String) throws -> [ChatTurn]
    func append(_ thread: String, _ turns: [ChatTurn]) throws          // keeps the newest `limit`
    func resumeId(_ thread: String, backend: String, now: Double) throws -> String?   // within the session TTL
    func setSession(_ thread: String, id: String?, backend: String, at: Double) throws
    func clear(_ thread: String) throws                                 // history and session; other keys stay
}

// Tracing
public struct SpanAttributes: Sendable { public var run: Int?; public var scope: String?; public var provider: String?; public var model: String?; public var ref: String? }
public struct SpanEnd: Sendable {
    public var ok: Bool; public var error = ""; public var usage: JSON = [:]; public var costUsd: Double?
    public var provider: String?; public var model: String?; public var ended: Double?
}
public protocol Tracer {
    /// Parent: `parent`, else the innermost open span on this thread, else the run's newest open step/work span. 0 = not recorded.
    @discardableResult func open(_ kind: String, _ name: String, _ attrs: SpanAttributes, parent: Int?, started: Double?) -> Int
    func close(_ id: Int, _ end: SpanEnd)
    func push(_ id: Int)
    func pop()
    var current: Int? { get }                                 // per thread
}
extension Tracer {   // today's Spans.with: suspensions close ok with "waiting: <error>"
    public func with<T>(_ kind: String, _ name: String, _ attrs: SpanAttributes, _ body: () throws -> T) rethrows -> T
}
public struct NoopTracer: Tracer { public init() }           // the default for framework components: open returns 0, the rest do nothing

// Checkpoints (today's `wf` row: next step + state, saved after every step)
public struct Checkpoint: Sendable { public var next: String; public var state: JSON }   // next "" = finished
public protocol Checkpointer {
    func load(_ thread: Int) throws -> Checkpoint?
    func save(_ thread: Int, _ checkpoint: Checkpoint) throws
}

// Agents (in SwilChainAgents since step 9; Blocking stays in Core)
public struct AgentInput: Sendable { public var text: String; public var thread: String; public var data: JSON? = nil; public var fresh = false }
public struct AgentOutput: Sendable { public var text: String; public var data: JSON? = nil; public var sessionId: String?; public var engine: String }
/// An actor guards its own state, but it is reentrant across awaits. A caller that needs one turn at a time (A2A) serialises turns itself.
public protocol Agent: Actor {
    nonisolated var name: String { get }
    func respond(_ input: AgentInput) async throws -> AgentOutput
}

// Bridging sync code and async code. Nothing else may cross between them.
public enum Blocking {
    /// From an actor: run sync work (a backend turn, a tool) on `queue` and await it. Never block the cooperative pool.
    public static func run<T>(on queue: DispatchQueue, _ work: @escaping () throws -> T) async throws -> T
    /// From a plain thread or queue (A2A worker, CLI): wait for async work. Never call it from an async context.
    public static func wait<T>(_ work: @escaping () async throws -> T) throws -> T
}
```

Host seams outside Core (signatures fixed here so each step does not re-derive them):

```swift
// SwilChainStore
public final class SQLiteDatabase: KeyValueStore {
    public init(path: @escaping () -> String, prepare: @escaping (SQLiteConnection) throws -> Void)
    // q / one / x / tx / blobPut / blobScan with today's DB signatures; one connection per thread and path
}
public final class SQLiteCheckpointer: Checkpointer { public static let ddl: String; public init(db: SQLiteDatabase, table: String = "wf") }
// SwilChainBackends
public struct BackendSettings {                              // read by the host for every run
    public var models: [String: String]; public var efforts: [String: String]   // tier → value
    public var featuresOff: [String]; public var retry: (attempts: Int, baseS: Double, maxS: Double); public var pool: String
}
public protocol RunObserver: AnyObject {                     // usage and limit signals (StudioCore: Quota)
    func rateLimit(_ backend: String, _ info: JSON) throws -> Bool          // Claude rate_limit_event (Quota.ingestClaude)
    func throttled(_ backend: String, resetsAt: Double?, _ why: String) throws
    func afterRun(_ backend: String) throws -> JSON?                        // Codex provider-reported reading
    func simulatedPool(_ pool: String, backend: String)                     // SimBackend
    func simulatedReading(_ pool: String, usedPct: Double, resetsAt: Double, note: String) throws
}
public protocol BackendHost: AnyObject {
    func binary(_ backend: String) -> String
    func settings(_ backend: String) -> BackendSettings
    func nativeTools(_ spec: RunSpec) -> Set<String>                        // → Providers.native (needs MCPServer roles)
    func mcpCommand(role: String, project: String, run: Int?, actor: String) -> MCPLaunch
    func extraMCPServers() -> [JSON]                                        // → Connections.servers
    func isCancelled(_ run: Int?) throws -> Bool
    func activity(_ run: Int, _ line: String)
    var observer: RunObserver { get }
    func stream(_ args: [String], stdin: String, cwd: String, timeoutS: Double, run: Int?,
                onLine: (String) throws -> Void) throws -> (code: Int32, why: String, err: String)  // StudioCore → Providers.streamer
    func sleep(_ seconds: Double)                                                                 // → Providers.retrySleep
}
extension AgentBackend { public func run(_ spec: RunSpec, queue: DispatchQueue, onSession: ((String) -> Void)? = nil) async throws -> RunResult }
// SwilChainAgents
public actor BackendAgent: Agent {                           // generic agent on one backend; history in ConversationMemory
    public init(name: String, backend: AgentBackend, base: RunSpec, memory: ConversationMemory? = nil, tracer: Tracer = NoopTracer(), queue: DispatchQueue = …)
}
// SwilChainAgents (also Agent, AgentInput/AgentOutput, ToolAgent, Router/RouterAgent, FairScheduler; see step 9)
public final class StateGraph {
    public typealias Node = (inout JSON) throws -> String?
    public init(nodes: [String: Node], routes: [String: Set<String>], checkpointer: Checkpointer, tracer: Tracer)
    public func run(thread: Int, from start: Checkpoint, attrs: SpanAttributes) throws -> JSON
}
// SwilChainMCP
public final class MCPToolServer {
    public init(name: String, instructions: String, tools: @escaping () -> [Tool], call: @escaping (String, JSON) -> String,
                lastImage: @escaping () -> String, onInitialize: ((JSON) -> Void)? = nil, onImage: ((String) -> Void)? = nil)
    public func handle(_ msg: JSON) -> JSON?                  // initialize, ping, tools/list, tools/call; nil for notifications
    public func serve()                                       // stdin → stdout, one JSON-RPC message per line
}
```

**Wiring pattern** (StudioCore). This is the facade for `Spans`; every other facade follows the same pattern:

```swift
enum Wiring {   // StudioCore/Composition/Wiring.swift: the only place framework objects meet Config and DB
    static let store = SQLiteDatabase(path: { Config.dbPath() }, prepare: DB.prepare)
    static let tracer = SQLiteTracer(db: store)
}
public enum Spans {
    @discardableResult
    public static func open(_ kind: String, _ name: String, work: Int? = nil, project: String? = nil, parent: Int? = nil,
                            provider: String? = nil, model: String? = nil, ref: String? = nil, started: Double? = nil) -> Int {
        Wiring.tracer.open(kind, name, .init(run: work, scope: project, provider: provider, model: model, ref: ref), parent: parent, started: started)
    }
    // close / with / workRoot / tree / … forward the same way
}
```

## Step checklist

Use these numbers in subsequent chats. Run the full Studio tests and release build, bump the plugin version, tick the step,
update the next-step pointer at the top and commit on its branch. Preserve the golden wire outputs and deployed DB schema throughout.

- [x] **0. Design** (`feat/swilchain-framework`).
- [x] **1. Guards and baseline** (`fw/00-guards`).
- [x] **2. Core protocols** (`fw/01-core`).
- [x] **3. Storage** (`fw/02-store`). Studio's `Spans` implements `Tracer` over the injected database.
- [x] **4. LLM / backends** (`fw/04-backends`, includes the earlier `0471955`). Backends owns the run contract, CLI adapters,
  retry wrapper, injected Sim, process runner and async entry. Studio binds config, tools and usage hooks. BackendAgent takes a Tracer.
  Core supplies LLM and the tests supply its fake. StudioCore re-exports the framework types and preserves Provider.
  Verified 461 tests, 2 skipped, 0 failures. Incremental release compile took 94 s and the app bundle built successfully.
- [x] **5. Tools** (`fw/05-tools`). Expose Tool, ToolRegistry, bounded arguments (including `i(name, range)`) and sandboxed
  Seatbelt, AgentTerm, AgentFiles and AgentWeb implementations as Tool values. Reuse the tool definitions already in Core.
  Keep role-to-tool policy in StudioCore, BoundsTests green and audit events identical.
  SwilChainTools holds ToolRegistry (one dispatch path: missing argument, bounds, call), `ToolParam.s/i/b/l`, Sandbox over an
  injected SandboxPolicy, AgentTerm (log sink), AgentFiles with Workspace path checks and Glob, WebTools (fetch, search URL) and
  TermScreen/Pty. Each exposes its tools as FunctionTool values, and MCPServer splices them in at today's position. Seatbelt and
  AgentWeb remain facades with the `fetcher` hook, and the write-scope check is a Workspace closure. Verified 466 tests, 2 skipped,
  0 failures, plus 5 in `ToolsFrameworkTests`. Goldens unchanged. Release build 91 s; `studio` 5,115,016 and `StudioApp` 13,800,328 bytes.
- [x] **6. MCP** (`fw/06-mcp`). Serve any ToolRegistry via JSON-RPC 2.0 over stdio and HTTP. Expose remote stdio tools as
  Tool values through StdioMCP. Configure MCPServer, OwnerMCP and Remote in StudioCore alongside the Xcode, GitHub and VS Code
  bridges. Extract the shared HTTP transport here. Match step 1 wire goldens byte for byte.
  SwilChainHTTP holds HTTPRequest/HTTPResponse (`Remote.Request/Response` typealiases), HTTPServer (query/form/esc/b64url,
  secureHeaders, the 1 MB one-request connection reader, `listen` returning an HTTPListener). SwilChainMCP holds MCPToolServer
  (`handle`, `handleLine`/`serve` for stdio, `http` for one message or a batch, `listen` at `/mcp`; a `registry:` convenience
  init), and MCPClient (`typealias StdioMCP`, `client:` names clientInfo, the bridges pass `game-studio`) with `remoteTools`
  giving MCPRemoteTool values. MCPServer and OwnerMCP each build one MCPToolServer (`rpc`) with their name, instructions,
  `MCPServer.hints` from today's name sets, `Presence.mark` (owner role) and `Privacy.used`; Remote's `/mcp` calls `rpc.http`.
  OwnerMCP's `call` now uses `ToolRegistry.invoke`. Deviation: MCP depends on Tools and HTTP (graph and FrameworkRulesTests
  updated). Bridges keep their own tool shaping. Verified 469 tests, 2 skipped, 0 failures (+3 in `MCPFrameworkTests`).
  Goldens unchanged. Release build 84 s; `studio` 5,183,624 and `StudioApp` 13,869,016 bytes.
- [x] **7. RAG** (`fw/07-rag`). Extract chunking, SQLite FTS5 keyword retrieval, embedding retrieval and rank fusion.
  Preserve Document provenance, scope and expiry. Make injection and secret-path filters pluggable. Put the CoreML embedder
  in its own target. Keep file classification and the Studio corpus in StudioCore.
  SwilChainEmbed holds WordPiece, CoreMLEmbedder and EmbedderLoader (`dirs`/`enabled` closures, per-instance cache); `Embed` keeps
  `override`, `current` and `modelDirs`. SwilChainRAG holds TextChunker/MarkdownChunker, DocumentFilter (SecretPathFilter,
  TermFilter, SecretValueFilter, InjectionFilter) run as a FilterChain, PassageStore, FTS5KeywordRetriever, EmbeddingRetriever,
  RankFusion and RankFusionRetriever (any Retrievers), SQLiteRetriever (DocumentIndex: `upsert` → IngestOutcome, remove,
  dropPassages, embed, embedPending, markExpired, `ddl`), VectorMath, TextExtract, WebDocumentLoader and RetrievalEval
  (answer, evaluate). `Rag` forwards to `Wiring.rag`/`Wiring.webSources` and keeps the scope rule, classify, ingestProject and
  refresh. Deviations: settings are per-component closures, not one `RAGSettings`; the `rag_*` DDL is `SQLiteRetriever.ddl`,
  appended to `DB.schema`; Guide's scoped vector backfill still queries `rag_fts` itself. Verified 472 tests, 2 skipped,
  0 failures (+3 in `RAGFrameworkTests`). Goldens unchanged. Release build 89 s; `studio` 5,371,944 and `StudioApp` 14,073,832 bytes.
- [x] **8. Memory** (`fw/08-memory`). Implement storage-backed conversation history with TTL and length limits, lesson
  storage with relevance recall, and a shared blackboard with file-hash-bound notes. StudioCore decides when to save.
  SwilChainMemory (Core only) holds KVConversationMemory (any KeyValueStore; `prefix`/`limit`/`sessionTTL`, `record`/`update`
  keep other keys), RetrieverMemory (any DocumentIndex; injected `scopes`, `rank`, `clean`, overfetch 3) and Blackboard (NoteStore,
  FileHasher with GitBlobHasher, `Limits` closure, path/text filters, redactor, stop words; InMemoryNoteStore). Wiring builds
  `conversations` (`agent.`, 60, 1800 s), `lessons` (project + shared, `Lessons.byMerit`) and `board` (StudioBoardStore over the
  `board` table). Deviations: ChatTurn gains `metadata` and ConversationMemory gains `replace` and `session` (for `ask --new` and
  `status.live`); Lessons still saves through `Rag.ingestText`, because its activity line needs added/updated, and recalls and
  forgets through the memory; the `board` DDL stays in `DB.schema`, as Memory has no Store dependency. Verified 475 tests, 2 skipped,
  0 failures (+3 in `MemoryFrameworkTests`). Goldens unchanged. Release build 82 s; `studio` 5,516,264 and `StudioApp` 14,201,768 bytes.
- [x] **9. Agents + multi-agent** (`fw/09-agents`). Collect the Agent actor protocol and BackendAgent, implement ToolAgent
  (LLM/tool loop with Memory and Retriever), generic Experts routing, a fair bounded scheduler and the checkpointed Workflow
  graph (nodes, edges, state and crash resume). Extract SQLiteCheckpointer and SQLiteTracer with their DDL. Define Studio's
  product pipeline in StudioCore. If needed, commit after the engine and record remaining work as step 9b before continuing.
  SwilChainAgents (Core + Backends) holds Agent/AgentInput/AgentOutput (moved from Core; `Blocking` stays there), BackendAgent
  (moved from Backends), ToolAgent (Settings; recall and retrieval go in a separate untrusted "reference data" message, never
  the system prompt, and injection-suspect passages are dropped; tools follow ToolRegistry's dispatch path, a FAIL answer is a
  failed tool span; history in ConversationMemory), Router (`route` → Routing with scores, "<name>: <reason>" skips and the
  greater-name tie-break; `best`, where the first highest wins) with RouterAgent, StateGraph (Definition with `node`/`edge`,
  `start`/`run`/`resume`, InMemoryCheckpointer) and FairScheduler (Job id/group, `reap`/`pick`/`start`/`tick`/`waitAll`).
  SQLiteCheckpointer (`wf`) is in Store, and SQLiteTracer (`spans`, with `root`, `tools`, `retries` and `tree`) is in the new
  SwilChainTrace. Both DDLs are appended to `DB.schema`. `Spans` is now an enum facade; workCost, stats and costLine stay,
  because they read `steps` and `audit`. ProductPipeline.swift holds the pipeline graph (routes, nodes, entry, `pipeline()`).
  Workflow.run keeps the entry, `feature_brief`, the root span and the blocked close. Experts and Scheduler use Router and
  FairScheduler, and their texts, order and leases are unchanged. Deviations: one Agents target, as the owner asked, in place
  of a separate SwilChainGraph; A2A will depend on Agents. Verified 482 tests, 2 skipped, 0 failures (+7 in
  `AgentsFrameworkTests`). Goldens unchanged. Release build 89 s; `studio` 5,692,856 and `StudioApp` 14,362,008 bytes.
- [x] **10. A2A** (`fw/10-a2a`). Serve any Agent with an Agent Card, SendMessage/GetTask/ListTasks/CancelTask, v0.3 aliases
  and a task store protocol with retention. Expose a remote agent as both Agent and Tool. Configure Studio's A2A through
  the generic server and preserve its wire format.
  SwilChainA2A (Core + HTTP + Agents) holds A2ACard (name, description, skills, modes, path, optional OAuth scheme → the v1.0
  and v0.3 cards), A2AServer (`rpc`, `cardResponse`, `route`, `listen`, `recover`, `wire`; Limits, Texts, optional host `tool`
  and Auditor; turns via `Blocking.wait` on its worker, `fresh` when the contextId changes), A2ATaskStore with A2ARetention
  (KVTaskStore, InMemoryTaskStore; every write prunes) and A2AClient (`card`, `call`, `send` polling GetTask, `get`/`list`/`cancel`;
  injectable Transport) with A2ARemoteAgent (thread → contextId) and A2ARemoteTool (`message`, `context_id`). Wiring builds
  `a2aTasks` (kv `a2a`) and `a2a` (StudioAgentActor on channel "a2a", the studio texts, audit actor `remote`, `{ A2A.waitCap }`,
  queue `studio-a2a`); `A2A` is a facade with the card value. Deviations: no `authenticate` in the server for Studio (Remote keeps
  its OAuth gate and passes the client; `route`/`listen` take one for other hosts); OwnerMCP is passed per request as
  `rpc(_:client:tool:)`, because Remote and the tests own it. Verified 485 tests, 2 skipped, 0 failures (+3 in
  `A2AFrameworkTests`). Goldens unchanged. Release build 84 s; `studio` 5,855,000 and `StudioApp` 14,524,232 bytes.
- [x] **11. Concurrency** (`fw/11-concurrency`). In framework targets, make public types Sendable, migrate shared mutable
  state from locks and queues to actors and make async the primary API. Keep synchronous StudioCore wrappers. Enable strict
  concurrency per target with zero warnings and record the toolchain and Swift language mode here.
  All 12 SwilChain targets select Swift 6 language mode individually (complete strict concurrency checking). SwiftPM tools version
  is 6.0. StudioCore, the executables and tests use Swift 5 language mode. Verified with Apple Swift 6.4.2
  (`swiftlang-6.4.2.1.9 clang-2100.4.1.1`, arm64, macOS 14 deployment target).
  Actors own the scheduler, terminal sessions, MCP client, A2A stores, in-memory notes and checkpoints, embedder cache and Core ML
  predictions. Blocking actors use dedicated serial executors. SQLite retains thread-affine transactions, and conversation updates
  use a single write transaction. File descriptor and callback handoffs retain synchronous synchronization. The sync Studio facades
  preserve the CLI, MCP and A2A contracts. Framework source and manifest guards cover Swift 6 mode and documented unchecked conformances.
  Verification: clean framework compilation with warnings treated as errors, unchanged goldens, and 492 tests (2 existing skips).
  Clean release build 99 s; packaged `studio` 6,392,080 bytes and `StudioApp` 15,043,632 bytes. The packaged CLI passed its help smoke test.
- [x] **12. HTTP LLM adapters** (optional, `fw/12-llm-http`). Implement Anthropic Messages and OpenAI-compatible chat
  (including Ollama and LM Studio), streaming, tool calls, structured output, usage and cost. Source API keys from Keychain
  and keep them out of logs. Test with offline URLProtocol stubs. Keep Studio routing unchanged.
  `SwilChainHTTP.HTTPLLM` accepts a model, wire API and full endpoint URL (including the local server’s
  `/v1/chat/completions`). Both completion methods use SSE. Supply a Keychain generic-password account
  (default service `SwilChain`), or omit it for a keyless server. A model-specific rate closure prices
  usage in USD per million tokens. Unknown prices yield nil, and zero rates represent free inference.
  Verified 498 tests (2 skipped, 0 failures), including six offline adapter tests. Release build passed in 89 s.
- [x] **13. Public API + docs** (`fw/13-public-api`). Publish each target as a SwiftPM library, audit symbol visibility,
  add public doc comments and DocC. Build four examples in tests (tool agent, RAG Q&A, MCP server, two agents over A2A),
  each under 60 lines. Verify framework-only tests and builds, document framework usage, add the 0.1.0 CHANGELOG and update
  Studio's manuals wherever described behaviour changed.
  All twelve library products build from a separate local package. The four compiled examples run against a fixture model,
  a temporary SQLite index, an MCP tool registry and loopback A2A. Every source-declared public symbol has direct or inherited
  documentation. All twelve DocC archives build. The framework guide, usage section and 0.1.0 changelog are in the checkout.
  Verified 502 tests (2 existing skips, 0 failures) and the release build. Studio command, wire and schema goldens are unchanged.
- [ ] **14. Separate repo** (optional, later). Present a plan for preserving history and consuming the framework over SwiftPM,
  first via a path and then a tagged URL. Cover build_app.sh, CI and install_codex references. Show the owner the plan
  before creating a repository.
  - [x] **14a. Package split** (`fw/14a-package-split`). The 12 targets, `Examples`, the framework tests and `CHANGELOG.md` moved to
    `studio/swilchain` (package `SwilChain`, identity `swilchain`); `studio/app/Package.swift` takes the 12 products by path. All 165
    `package` declarations became `@_spi(Internal) public`. The framework-only tests (`*FrameworkTests`, `BackendsTests`, half of
    `StoreTracerTests`, `FrameworkRulesTests`) moved with a framework-side `Base`, `Locked` and `ConceptEmbedder`; Studio gained
    `FrameworkBoundaryTests`. `build_app.sh --install` and CI run both suites. Verified 51 framework + 452 Studio tests (2 existing
    skips, 0 failures; 502 before plus the boundary test), unchanged goldens, 12 DocC archives with no SPI symbols in the symbol
    graph, clean release build 100 s, `studio` 6,520,136 and `StudioApp` 15,205,944 bytes.
  - [x] **14b. Own repo** (private `0123azhar/swilchain`, tag `0.1.0`; done 2026-11-24). Result: 15 framework commits from `fw/00`
    with a file tree identical to `studio/swilchain` at `d0c11db`, plus the repo files. Only framework paths and no secrets in its
    history; 51 tests, a warnings-as-errors build and 12 DocC archives pass. Deviation: the pre-split `StoreTracerTests` path was left
    out (its Studio half stays at that path), so the framework copy's history starts at 14a. Sibling checkout: `../swilchain`. Plan: Merge `fw/00`…`fw/14a` into `main`, then in a scratch
    clone run `git filter-repo` keeping `studio/swilchain/`, `studio/app/Sources/SwilChain*`, `studio/app/Examples/`,
    `studio/app/Tests/SwilChainTests/`, `studio/app/CHANGELOG.md` and the moved test files' old paths, renaming each to the repo root
    (`Tests/StudioCoreTests/` → `Tests/SwilChainTests/`). Pre-`fw/01` history stays in game-producer (noted in the README). Check: only
    framework paths, clean secret scan, build and tests pass. Add `AGENTS.md` + `CLAUDE.md` (`@AGENTS.md`), README and CI (macos-15:
    build with warnings as errors, tests, DocC). Push and tag `0.1.0` (no `v`).
  - [x] **14c. Tagged URL** (`fw/14c-tagged-url`, done 2026-11-24). Studio takes `.package(url: …swilchain.git, exact: "0.1.0")`
    (exact rather than `upToNextMinor`, so a bump is always an explicit edit), or `.package(path:)` when `SWILCHAIN_PATH` is set;
    `Package.resolved` is tracked and `studio/swilchain` is deleted. `Apple.pinnedResolution` adds `--disable-automatic-resolution`
    to the studio's self-build and self-test unless `SWILCHAIN_PATH` is set; `build_app.sh` and `check.sh` do the same.
    `Resources/commit` keeps its format (the app compares it with HEAD) plus ` + local SwilChain`; `Resources/swilchain` holds the
    version. Deviation from the plan: no Actions cache or token secret. At the owner's request everything runs on the Mac
    (`studio/app/check.sh local | pinned | toolkit`) and the workflows start only by hand (deleted on 2026-12-22). Verified: clean build with an empty SwiftPM cache
    (authenticated fetch, no credentials in the log); local override leaves `Package.resolved` unchanged; a fresh worktree with git
    blocked from GitHub builds the QA app and StudioApp and passes 453 tests from the warm cache; SwilChain 51 and Studio 453 tests
    (2 skips) pinned and local; toolkit checks; universal DMG (arm64 + x86_64, minimum macOS 14.0, ad-hoc signed, not notarized).
  - **Releases after 14c.** `0.1.1` (2026-11-24, branch `tests/phase2`): `Sh.run` waits on a termination signal (Studio suite
    269 s → 81 s), `JSON.parse` refuses trailing data and nesting deeper than 256, `HTTPServer.query` drops empty names; framework
    tests grouped by module. One pin bump (`exact: "0.1.1"` + `Package.resolved`); `check.sh pinned` 444 tests, 1 opt-in skip.
    `0.2.0` (2026-11-24): the first public release, a fresh source snapshot of `0.1.1` (no API change) in
    `0123azhar/swilchain-public`, so the package identity is `swilchain-public`. Studio pins `exact: "0.2.0"` and takes the
    products from the `SWILCHAIN_PATH` folder name, so `../swilchain` and `../swilchain-public` both work for `check.sh local`.
    `0.4.0` (2026-12-01): run capture and diagnostics, which Studio's opt-in captures and Diagnostics capture panel use.
    Studio pins `exact: "0.4.0"`; `check.sh pinned` 455 tests, 2 skipped.
    `0.4.1` (2026-12-22): fixes only, no API change. MCP peers and terminal commands that stop talking, web pages that are hostile or
    broken, a ctrl-c right after a command starts, and the crash of older compilers in 0.4.0. That fix built with Xcode 16.4 and
    26.6; the later ones were built with Xcode 27.3 only. Studio pins `exact: "0.4.1"`.
    `0.4.2` (2026-12-23): fixes only, no API change. Studio gets file tools that refuse links which hide where they lead, a cancel
    that ends all a provider's CLI has started, arguments and file names with letters outside ASCII, keyword search in any script,
    and captures that say when a count is unknown. Built with Xcode 27.3 only. Studio pins `exact: "0.4.2"`.
    `0.4.3` (2026-12-23): fixes only, no API change. Studio gets private keys and long tokens that are hidden to their end, also in
    terminal output, a file search that stays in the app's folder and finds what its path and glob name, and Claude runs that broke
    off counted as failed. Built with Xcode 27.3 only. Studio pins `exact: "0.4.3"`.
    `0.4.4` (2026-12-24): fixes only, no API change. Studio gets commands that end when 64 or more run at once, output kept when a
    command leaves a program running, Codex turns that recover a lost connection counted as done instead of run again, finished turns
    no longer reported as timeouts, and hung MCP servers that are ended. Built with Xcode 27.3 only. Studio pins `exact: "0.4.4"`.
    `0.4.5` (2026-12-25): adds `file_outline`, no other API change. Studio's agents and `studio outline` find code without reading files. Built
    with Xcode 27.3 only.
    `0.4.6` (2026-12-25): Codex waits for a tool of the host as long as the run may take, no API change. Built with Xcode 27.3 only.
    `0.4.7` (2026-12-25): an extra tool server takes its secrets from named variables (`envFrom`, `headersFrom`).
    `0.4.8` (2026-12-25): a stdio server ends with its `MCPClient`, and `close()` ends it at once. Studio pins `exact: "0.4.8"`.

### Historical implementation notes

Step numbers in the following baseline notes refer to the original branch names.

- **fw/00-guards**: golden tests only, no production code. *Done 2026-11-18 on a branch cut from `feat/swilchain-framework`,
  because this plan is not on `main` yet. Beyond the list below it adds `Guard*Tests` that characterize each area that moves (map
  below). It also adds MCP and A2A wire transcripts as goldens. `FrameworkRulesTests` also checks each target's dependencies and
  `import` lines against the graph, and tests its own checker. One failure predates this step:
  `ProvidersTests.testCodexReachedWeeklyLimitUsesWeeklyReset`. Its fixed reset time, 2026-11-18 13:48 UTC, is now in the past.*
  - `GoldenTests`: sha256 of the canonical `JSON.dump` of each of:
    - `sqlite_master` of a fresh `studio.db` (type, name, sql; sorted by name)
    - `initialize` and `tools/list` for every `MCPServer.roles` key, and for `OwnerMCP`
    - `CLI.commands` (name, usage, help, pos)
    - the A2A card (v1 and v0.3, fixed issuer)
    - `RunResult` from recorded Claude, Codex and Gemini stream fixtures via `Providers.streamer`
    - `Activity.summarize` over the same fixtures

    On a mismatch, write the dump to `$TMPDIR/golden-<name>.json` and fail with that path.

    *Since 2026-11-24 (`tests/phase2`) the digests are readable fixtures in `app/Tests/Fixtures/v1`, checked by a `…ContractTests`
    class in each owner's test file (filter `"Guard|Contract|FrameworkRules"`); a mismatch names the first differing field.*
  - `FrameworkRulesTests`: scan `Sources/SwilChain*/**/*.swift` (found from `#filePath`) and fail on any of `Config.`, `DB.`,
    `StudioCore`, `.game-studio`, `GAME_STUDIO_HOME`, `gsHome`, `nonisolated(unsafe)` or a stored `static var`. Check that no SwilChain
    target in `Package.swift` lists `StudioCore`. Until step 01 the scan finds no files and the test passes.
  - Guards per step (run them all with `swift test --filter "Guard|Golden|FrameworkRules"`):
    - 02 Store, 04 Graph: `GuardGraphTests`, which checks the `wf` saves, resume, the approval-only save before rethrowing, spans,
      route and unknown-step texts, and reopen/rerun
    - 03 Trace: span rows in `GuardGraphTests`
    - 05 Embed, 06 RAG: `GuardRAGTests`, which covers keyword search and a fake Embedder
    - 07 Memory: `GuardMemoryTests` (Lessons and Board) and `StudioAgentTests`
    - 09 MCP: `GuardMCPTests`, `golden mcp.*` and `BoundsTests`
    - 10 Backends: `GuardBackendsTests` (Sim and Retrying) and `golden backend.*`/`activity.summarize`
    - 12 A2A: `GuardA2ATests` and `golden a2a.*`
    - 02 Store also changes the DB facade under the scheduler, so `GuardSchedulerTests` guards it too
- **fw/01-core**: `Package.swift` gets the `SwilChainCore` target, and `StudioCore` depends on it. *Done 2026-11-19, stacked on
  `fw/00-guards` because step 00 is not on `main` yet. Same 453 tests, goldens unchanged, only the known step-00 failure. Release build
  100 s; `studio` 4,892,584 bytes (−8%), `StudioApp` 13,578,216 bytes (−3%). Deviations: `ShResult` gained a public memberwise init,
  `Process.stop(grace:)` is `package`, and `DB.secretKey`/`secretVal` stay as forwards to `Redactor.standard.keys`/`values`.
  `ToolDispatch.missing` exists, but the `call`s in MCPServer and OwnerMCP keep their own (equivalent) check until step 09.*
  - Move JSON.swift and Util.swift (with `StudioError` → `SwilError` + typealias), Redactor, and the OutputModel family (+ typealiases).
  - Move RunSpec, RunResult and `AgentBackend` (+ `typealias Provider`), `Embedder`, and the Tool family (MCPServer forwards `bounded`,
    `fmt`, `audited`, `schema` and the ranges; `typealias Tool`/`Param`).
  - Add the new protocol files (LLM, Retriever, Memory, Tracer, Checkpointer, Agent, KeyValueStore, Auditor) and `Blocking`.
  - Add `StudioCore/Exports.swift`, and fix the two `StudioCore.environment()` calls.
- **fw/02-store**: `SwilChainStore` (+ the `sqlite3` link, moved off StudioCore). *Done 2026-11-19, stacked on `fw/01-core`
  because steps 00–01 are not on `main` yet. 456 tests (+3 in `StoreTracerTests`), goldens unchanged, only the known step-00 failure.
  Release build 97 s; `studio` 4,949,784 bytes, `StudioApp` 13,635,480 bytes (both within 1% of step 01). Deviations, at the owner's
  request: `NoopTracer` is added to Core, and `Spans` is now a `Tracer` struct over `SQLiteDatabase` (`Wiring.tracer`) with its static API
  kept as the facade (step 03 moves it); the studio schema stays whole in `DB.schema`, so `SQLiteCheckpointer` and the `wf` DDL move to
  step 04, their first user. `SQLiteConnection.init(path:prepare:)` runs `prepare` itself, as `Conn.init` did; StudioCore keeps
  `typealias Conn` and `init(path:)` so AdaptiveTests stays unchanged. Diag still imports `SQLite3` for its own connections
  (that autolinks sqlite3).*
  - Add `SQLiteDatabase`, `SQLiteConnection` and `SQLiteCheckpointer` (+ the `wf` DDL).
  - Create `Wiring.swift`. `DB` becomes a facade: `prepare` holds hardenHome, the schema, the ALTERs and the migration, and the schema,
    audit, leases and helpers stay.
  - Add a `StudioAuditor: Auditor` over `DB.audit`.
## Baseline

Measured at step 00 (2026-11-18) on an Apple M2 Pro (10 cores) with Swift 6.4.2. Each later step re-measures. Its tick line notes
any change in test count, or a build time or binary size that moved by more than 10%. The goldens must stay unchanged.

| Measure | Value | How |
|---|---|---|
| Tests | 453 executed: 404 before step 00 plus 49 guards. 2 are skipped as known bugs, and 1 failure predates this step (see step 00) | `cd studio/app && GAME_STUDIO_HOME=$TMPDIR/gshome swift test` |
| Test time | 272 s in XCTest, 4 min 36 s wall | same run |
| Clean release build | 106 s (108 s wall) | `swift build -c release --scratch-path <empty dir>` |
| Release binaries | `studio` 5,344,920 bytes, `StudioApp` 14,005,736 bytes | `ls -l` in that build's `--show-bin-path` |

## Pitfalls

- `@_exported` re-exports **public** symbols only, and `@testable import StudioCore` does not reach into moved modules. Make shared
  internals `@_spi(Internal) public` (formerly `package`) wherever the owner should not see them as API. An `@_exported` import in one
  file does not give other files SPI access: each file needs its own `@_spi(Internal) import`.
- Keep `DB.conn()` resolving the path on every call, and keep caching one connection per thread and path. A snapshot of the path breaks
  every test, because each test sets its own `GAME_STUDIO_HOME`.
- The span stack and DB connections are per thread. Worker threads (parallel experts) have no stack and use the run's newest open span.
  Keep exactly that lookup.
- `StateGraph` saves before rethrowing only for `.awaitingApproval`. Other suspensions rethrow without a save, as today. Do not
  "improve" this.
- MCP `inputSchema` carries `type` only (arrays of strings) and never ranges or `maxLength`. Bounds are enforced at dispatch, not
  advertised.
- Inside `MCPServer`, `Tool` means `FunctionTool` (the typealias); everywhere else it means the protocol.
- `sqlite3` linking moves to Store, CoreML and Accelerate imports go to Embed, and Accelerate also goes to RAG (for `dot`). StudioCore no
  longer links sqlite3 directly.
- None of this ships in the app: `build_app.sh` copies only `studio/README.md` and `docs/studio/`, and the Guide indexes only those.
  Keep this file in `studio/`.
