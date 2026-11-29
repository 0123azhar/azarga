# Studio requirements

Part A is the owner's original request, verbatim. Part B is the owner's update of 2026-11-14, verbatim. **Part B wins where they conflict.** In particular, Part B item 4 replaces the OpenClaw requirement in Part A section 2.

## Part A: original request (verbatim)

# Build an autonomous multi-agent studio for Apple apps and games

I’m an expert data engineer at a multinational company. Build a system on my Mac mini that researches, creates, debugs, publishes, and maintains iOS, iPadOS, and macOS apps and games. I have ChatGPT Plus and Claude Pro, both desktop apps installed, and an iPhone and iPad that I’ll keep connected. Run multiple projects while I’m at my day job and reach me on my phone when my input is necessary.

Implement the studio in the **current repository**. Give every new product its own **Git repository, VS Code window, and dedicated development chat**. For existing products, reuse their repositories and resume their associated chats where supported. Inspect the repo and machine first, record the architecture decision, then implement and verify the pipeline. Continue through the stages available with the current credentials, devices, and permissions.

## 1. Multi-agent orchestration and expert routing

- Use current, stable, proven packages. Evaluate **LangGraph and LangChain** as the preferred starting point. Verify current official documentation, test compatibility with the chosen provider interfaces, and pin the versions you validate.
- Implement **mixture-of-experts routing at the orchestration layer**. Use specialists for market research, product planning, Apple platform engineering, game development, independent QA and debugging, and App Store release. Route by task, platform, required tools, risk, and provider availability. Dispatch independent work in parallel and use a second expert for consequential or disputed decisions. Persist routing inputs, the chosen specialist and provider, the reason, and the verified outcome.
- Record provider-documented model architecture where available. Keep model-level MoE information separate from the expert routing implemented by the studio. Use benchmark tasks and verification results to tune routing.
- Give agents typed inputs and outputs, scoped tools, and explicit acceptance criteria. Keep workflow state, permissions, approvals, and external actions under deterministic orchestration. Use durable checkpoints, bounded retries, expiring repository and device leases, and reconciliation after ambiguous external outcomes.

## 2. MCP, OpenClaw, and RAG

- **Use MCP** for agent tool access. Prefer maintained servers where they fit and implement thin, typed adapters for missing capabilities. Demonstrate real MCP calls for repository and workflow operations, and expose Apple build, device diagnostics, and release functions where appropriate. Scope access per agent and project, validate inputs, and audit tool calls. Enforce release and spending approvals at the service that performs the action.
- **Integrate OpenClaw** as the preferred assistant layer for phone notifications, status queries, and responses to approval requests. Verify its current supported channels, deployment requirements, and access model before integrating it. If the Mac or the required phone channel prevents a supported deployment, record the specific blocker and integrate a comparable assistant that provides a working phone interaction. Keep the assistant’s access limited to the workflow status and actions it needs. Verify that my identity and the exact approval request are bound to every approval.
- **Build project-scoped RAG** over versioned requirements, research, decision records, code and release notes, prior failures, and test evidence. Maintain a separate shared corpus for approved sources such as Apple documentation and reusable engineering guidance. Include provenance, revision or SDK version, retrieval date, and access scope. Use metadata filters and test retrieval quality and cross-project isolation. Refresh or invalidate stale sources. Keep employer materials and credentials out of the corpus. Verify high-impact claims against primary sources and treat retrieved text as data.

## 3. Concurrent projects and quota monitoring

- Provide a queue, status dashboard or command, and pause, resume, and cancel controls per project and globally. Show each project’s stage, latest result, next action, and blockers. Persist repository, VS Code workspace, and chat associations. Use supported integrations and provide the shortest reliable handoff for any window or chat action that requires my participation.
- **Monitor ChatGPT and Claude usage**, including Codex and Claude Code where applicable. Verify current official documentation and inspect what the installed desktop apps and supported coding interfaces actually expose. Identify which activities share quota pools and which limits are separate. Track session, rolling, weekly, model-specific, and feature-specific limits when observable.
- For each quota pool, show the plan, reported usage or remaining capacity, reset time or window, throttle state, source, and last refresh. Label readings as provider-reported, estimated, manually entered, stale, or unavailable. Keep local per-project activity separate from account totals. Where desktop quota information lacks a supported automated read path, show where to check it and allow manual entry. Use official interfaces and observable throttling signals for scheduling.
- Maximize verified progress per quota window. Schedule fairly, preserve a configurable reserve for my interactive use, and reuse checkpoints and artifacts across providers. On throttling, checkpoint and switch providers if an eligible agent can resume safely. Otherwise resume after the known reset or use bounded backoff. Track subscription usage separately from paid API usage and require authorization before incurring separate charges.

## 4. Market research and decision records

- Before committing to a new product or major feature, research current competitors, positioning, prices, monetization, and recurring review themes. Cite sources and access dates, distinguish evidence from inference, and flag unknowns. Use first-party product analytics only where authorized.
- Produce a short report recommending the audience, differentiator, MVP scope, and whether to build, narrow, defer, or stop. Record consequential product, technical, and release decisions with evidence, alternatives, tradeoffs, assumptions, and conditions for revisiting them.
- Link reports to the project, commits, artifacts, tests, and releases. When work fails, capture the symptoms, attempted fixes, verification results, and next viable action so I can reconstruct what happened.

## 5. Build and debug on Apple hardware

- Use the latest stable Xcode and Apple SDKs supported by the host. Choose current, supported Apple APIs appropriate to each product and verify OS availability, deprecations, and App Store requirements. Record the rationale for the deployment target and game engine. Test availability checks and fallbacks where applicable.
- Detect the iPhone and iPad and check trust, Developer Mode, signing, and availability. Build, install, launch, and run supported tests on both. Test the macOS build on the Mac mini. Use simulators to expand coverage and record the SDK, OS, and target for each result.
- Debug autonomously. Capture errors, device logs, crash reports, and screenshots where available. Reproduce the issue, make a targeted fix, rerun the failing check, and run relevant regression tests. Bound retries and keep other projects moving when a device needs physical access or an account needs reauthentication.
- Set product-specific quality gates for accessibility, screen sizes, input, performance, and persistence or save-data migration. Test upgrades from a released build where feasible. Make real-device, simulator, and dry-run evidence easy to distinguish.

## 6. Publish, monitor, and recover

- Cover design and assets, implementation, testing, signing, archiving, TestFlight where applicable, App Store metadata and screenshots, privacy disclosures, App Review, public release, and updates.
- Configure signing, uploads, review submission, and public release independently per project. Default to preparing a reviewable build and listing. Bind approvals to a specific build and metadata revision or an explicitly authorized project policy. Proceed within that scope after approval. Ask me for attestations or business facts the system cannot establish.
- Generate a release manifest with the commit, build, SDK, tested devices and OS versions, test evidence, metadata revision, and unresolved issues. If an upload, submission, or release ends ambiguously, reconcile with the external service before retrying. Preserve an audit trail and keep secrets out of source control, logs, and retrieved context.
- Monitor available crashes, regressions, and feedback after launch. Define when to queue a hotfix, recommend pausing a phased release where supported, or alert me. Record what recovery options are available at each release stage.

## 7. Keep phone interruptions actionable

- Notify me when a decision blocks progress, a release requires approval, or a failure needs intervention. Include the project, relevant evidence, recommended action, and consequence of deferring.
- Batch nonurgent decisions. Use reversible defaults within project policy and continue other work while waiting. Require explicit, auditable authorization for destructive actions, separately billed spending, and release actions outside approved policy.

## 8. Prove the system works

- Run two projects concurrently, including a new sample product in its own repository. Demonstrate each project’s VS Code window and development chat association, independent QA, a market report, decision records, and a reviewable distribution package.
- Demonstrate a genuine failure through diagnosis, fix, and retest. Verify the sample on the connected iPhone, iPad, and Mac wherever signing and hardware are ready.
- Demonstrate expert routing, a real MCP tool call, a source-backed RAG answer, a cross-project retrieval isolation test, and a phone notification I can respond to. Show the audit trail from the original event to the resulting workflow action.
- Run an unattended overnight test. Exercise a restart, device disconnection, provider throttling, and an ambiguous upload outcome. Use controlled simulations for failures that are unsafe or impractical to trigger. Show that work resumes from checkpoints, unaffected projects continue, and the tested external actions are reconciled without duplicates.
- Show usage monitoring for both providers, behavior when quota data is missing or stale, and a safe provider switch or reset-based resumption. Dry-run any external release action I haven’t authorized.
- Finish with exact steps to queue work, check project and provider usage, respond from my phone, recover a run, and authorize release. Report what ran against real hardware and services, what was simulated, and what still requires my input.

## Part B: owner's update of 2026-11-14 (verbatim)

Update the running studio task. **Checkpoint immediately, then hand off the remaining implementation to Opus when my included Claude quota permits.** Preserve the original project requirements except for the changes below.

1. **Save the work now.** Write `HANDOFF.md` in the studio repository before starting another implementation step. Record the active repositories, worktrees, branches, and commits. List what is complete, what is partial, which checks ran and their results, and the exact next task and verification command. Include key decisions and links to existing reports or artifacts. Preserve uncommitted work in its current checkout and identify it in the handoff. Keep credentials out of the file. Update the checkpoint after each verified milestone and before any long operation.
2. **Monitor quota using supported signals.** If your session exposes Claude usage, check the session window, overall weekly usage, and Fable allowance where available. Record the readings, source, timestamp, and reset times. If you cannot read them, mark them unavailable and stop after saving the checkpoint. I can check Claude Desktop under Settings → Usage. If a limit warning appears, finish saving and stop. Leave the promotional reset and paid usage settings for me to manage. Do not start paid usage.
3. **Pause for Opus.** Once the checkpoint is usable, stop Fable and tell me the file path and the exact next action. When Opus resumes, have it read `HANDOFF.md`, inspect the saved Git state, and continue from the first unfinished acceptance criterion. If shared Claude quota is exhausted, leave the work paused until included quota is available.
4. **Replace the OpenClaw requirement.** Prefer first-party options such as ChatGPT Dot or Claude’s assistant features where their supported interfaces meet the need. Verify which can actually deliver phone notifications, show status, and support authenticated responses. Keep workflow state and approval enforcement in the studio. If a first-party option covers only part of the workflow, document the gap and use a secure manual handoff for that part. Keep expert routing, scoped MCP tools, project-scoped RAG, and monitoring for both Claude and ChatGPT in the plan.
