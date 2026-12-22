# ADR-0001: Autonomous studio architecture

- Status: accepted, 2026-11-14. Decision 1 (LangGraph orchestration in Python) is superseded: the engine was rewritten in Swift (`studio/app`, v0.2.17) with the same database, checkpoints in table `wf`, and the Python code was removed.
- Scope: the `studio/` orchestrator added to this repo. The `game-studio` plugin (interactive skills, agents, `gs` state) is unchanged and is reused.

## Context (verified on this Mac, 2026-11-14)

| Fact | Evidence |
|---|---|
| macOS 27.2.1, Xcode 27.2 (27B52), SDKs iOS/macOS 27.2 | `sw_vers`, `xcodebuild -version -showsdks` |
| iPad (10th gen, iPadOS 27.2) paired, Developer Mode on, available. iPhone 13 Pro (iOS 27.0.1) paired, Developer Mode on, **unavailable** at inspection time | `xcrun devicectl list devices` |
| One signing identity: `Apple Development` on a personal team. The only provisioning profile is Xcode-managed with a 7-day expiry, which is what a free personal team produces | `security find-identity`, profile plist |
| No simulator runtimes installed, 23 GB free disk | `xcrun simctl list runtimes`, `df` |
| Claude Code 2.1.322 (VS Code extension binary), logged in with a **Pro** subscription | `claude auth status` |
| Codex CLI 0.167 (ChatGPT desktop bundle), logged in with a **Plus** subscription | app-server `account/read` |
| No `claude`, `codex`, `gh`, `uv` or `godot` on `PATH`. Node is v22.22.0 | `command -v` |
| Local Ollama server with `qwen3.5-code:9b` (tool calling) | `GET :11434/api/tags` |
| One existing product: a native Swift game (release-prep) | `~/.game-studio/registry.json` |

Constraints from the request and from `AGENTS.md`: work on subscriptions (no separately billed API use without authorization), keep token cost low, work the same from Claude Code and Codex, keep deterministic control over state, approvals and external actions.

## Decision

1. **Orchestration: LangGraph 1.2.21 with the SQLite checkpointer (`langgraph-checkpoint-sqlite` 3.1.3).** One graph run per work item, `thread_id = work-<id>`. Used features: checkpoint after every node, `interrupt()` for approvals, `Send` for parallel fan-out, `RetryPolicy` for bounded retries. All four are exercised against the pinned versions in `studio/tests/test_compat.py`.
2. **LangChain is not used for model calls.** `langchain-core` is present only as a LangGraph dependency. `langchain-openai` 1.8.0 refuses to start without an API key, and `langchain-anthropic` 1.7.10 exposes only API-key auth, so both mean separately billed API usage. They stay out until spending is authorized (`studio authorize-spend`).
3. **Provider interface: the subscription CLIs, run headless as subprocesses** behind one typed `Provider` protocol: `claude -p --output-format stream-json --json-schema` and `codex exec --json --output-schema`. A `sim` provider with scripted behaviour exists for tests and fault injection.
4. **Expert routing lives in the studio, not in a model.** A deterministic router picks a specialist (market research, product planning, Apple engineering, game development, QA and debugging, App Store release) and then a provider and model tier, from task kind, platform, required tools, risk, live quota state and measured success rates. Consequential or disputed decisions get a second expert on a different provider. Inputs, choice, reason and verified outcome are stored in the `routing` table. A model's internal architecture never drives routing. (Amended 2026-12-23: the separate `model_registry` record is gone; nothing read it.)
5. **Agents get typed input and output and scoped tools.** Each run has a JSON-schema result, an allowlist of built-in tools, and one MCP server instance bound to its role and project. Agents never commit, sign, upload or approve. Graph nodes do that in plain Python after checking acceptance criteria themselves.
6. **MCP: one studio server on the official SDK (`mcp` 2.3.0, stdio).** It exposes repository, workflow, RAG, Apple build and device, and release tools. Role and project are fixed at launch, inputs are validated, every call is audited. Release and spending approvals are checked inside `release.py`, the code that performs the action, so no caller can skip them.
7. **Assistant layer: first-party only (amended 2026-11-14, owner change 4; supersedes the OpenClaw/Telegram decision).** A Claude Code Remote Control session (`studio-assistant`) is used for phone push notifications, status and discussion. It is bound to the studio MCP server in the `assistant` role, which can read status and usage only. It never sees approval codes and cannot approve anything. Approvals use the secure manual handoff: `studio approve <code>` run on the Mac as the owner's OS user. All enforcement stays in `approvals.py`/`release.py`. ChatGPT dots are not available on the owner's plan. Codex remote access only steers Codex threads. No OpenClaw, Telegram or ntfy. Evidence and gaps: `docs/studio/assistant-layer.md`.
8. **RAG: SQLite FTS5 (BM25) in the studio database**, one scope per project plus a `shared` scope. The scope is fixed by the caller's binding, not by tool input. Every chunk carries provenance, revision or SDK version, retrieval date and expiry. No vector store yet.
9. **State: one SQLite database (WAL) under `$GAME_STUDIO_HOME/studio/`**, with a hash-chained audit table, expiring leases for repositories and devices, and an `external_actions` table keyed by idempotency key for reconciliation. Product repos keep `.game/state.json` as the human-facing task state.
10. **Apple pipeline: thin adapters over `xcodebuild`, `devicectl` and `simctl`.** Every result is stored as evidence tagged `real-device`, `mac`, `simulator`, `dry-run` or `simulated`.
11. **Quota: provider-reported readings from supported interfaces.** Codex: app-server `account/rateLimits/read`. Claude: the `rate_limit_event` message in headless `stream-json` output. Anything else is labelled estimated, manual, stale or unavailable.

## Alternatives considered

| Option | Why not |
|---|---|
| Hand-written state machine, stdlib only | Matches the plugin's stdlib rule, but checkpointing, interrupts and parallel fan-out would have to be rebuilt and tested here |
| LangChain agents with `ChatAnthropic` / `ChatOpenAI` | Needs API keys, which is separately billed spending the request forbids without authorization |
| Claude Agent SDK or OpenAI Agents SDK as the orchestrator | Ties control flow to one provider. The request needs a provider switch on throttling |
| CrewAI or AutoGen | Control flow is decided by a model. The request asks for deterministic control of state, approvals and external actions |
| Temporal | Strong durable execution, but it needs a server and a database for a single Mac mini |
| Maintained MCP servers (`mcp-server-git`, Apple's `xcrun mcpbridge`, XcodeBuildMCP) as the agents' tools | They do not know about leases, project scope, the audit log or approvals. `mcpbridge` also needs Xcode running with the project open. `mcpbridge` is offered for interactive chats only |
| Chroma or `sqlite-vec` embeddings for RAG | No embedding model is installed and the corpus is small. BM25 with metadata filters passes the retrieval tests in `studio/tests` |

## Trade-offs and assumptions

- The CLIs' JSON output is the contract. A CLI update can change it. `studio doctor` probes both and the adapters fail closed (unknown output counts as a failed run, never as success).
- Fresh context per agent run costs a small prompt overhead each time and saves the much larger cost of a long shared conversation. The per-project "dev chat" is a separate, persistent session for the user.
- The Claude quota reading is only refreshed when a headless run happens. A probe run costs about 1.5k tokens, so it is rate-limited.
- A free personal Apple team can sign for the connected devices and cannot upload to App Store Connect. Upload, review submission and release are implemented and run as dry-runs until a paid membership and an API key exist.
- Assumption: one Mac, one user, tens of work items a day. SQLite is enough.

## Revisit when

- Paid API use is authorized (add LangChain chat models as extra providers).
- The corpus passes roughly 50k chunks or lexical recall@3 on the eval set drops below 0.8 (add embeddings).
- LangGraph ships a new major version, or either CLI changes its headless output format.
- More than one machine runs work (move the queue and leases to Postgres).
