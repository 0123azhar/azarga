# ADR-0002: Adaptive staged model system

- Status: proposed, 2026-11-18.
- Scope: `studio/app` routing, workflow and learning. This is an orchestration-level system; it does not claim to train or alter provider foundation models.

## Decision

Replace the current single learned routing score with a **gated, multi-stage decision system**. Cheap, deterministic and locally trained models decide which evidence to retrieve, whether work is code- or proof-bound, which specialist/model tier to call, and whether another agent call has positive expected value. Frontier models remain bounded executors and reviewers, never the workflow controller.

The objective is not “fewest calls.” It is maximize **verified acceptance criteria per fresh token and elapsed minute**, subject to no lower device-proof rate, regression rate or owner-intervention rate than a matched single-frontier baseline.

```text
request + repository + live diagnostics
          │
          ▼
S0 policy / safety / deterministic checks ────────────────┐
          │                                                │ hard stop, device task,
          ▼                                                │ or zero-token action
S1 intake classifier + complexity/uncertainty estimator ──┤
          ▼                                                │
S2 evidence and context selector ─────────────────────────┤
          ▼                                                │
S3 cost/latency/success router (shadow first) ─────────────┤
          ▼                                                │
S4 bounded specialist execution ──► S5 verifier ensemble ─┤
          │                               │                │
          └──────────── repair policy ◄───┘                │
                          │                                │
                          ▼                                │
                  S6 outcome + lessons + off-policy data ◄─┘
```

## Diagnostic basis

The live Studio database inspected on 2026-11-18 shows that more generation is not the main bottleneck:

| Signal | Observation | Architectural implication |
|---|---:|---|
| QA/debug | 4.84M fresh tokens in 72 agent calls; QA-debug alone used 2.11M in 49 calls | Predict review/repair value and cap repeated review before dispatching it. |
| Build | 19 routes: 10 verified, 6 failed, 2 had no eligible provider | Route build by expected verified outcome, but make quota/provider eligibility a first-class feature. |
| Large work | Work 22 used 1.47M fresh tokens and 3,696 summed agent seconds | Enforce marginal-value budgets and an early proof-bound exit. |
| Open failures | Most are missing physical-device/owner evidence, especially AlarmKit proof | Detect proof-bound work before an LLM retry; schedule device/owner action or stop. |
| Existing telemetry | `spans`, `steps`, `routing`, `evidence`, `failures`, quota and audit already capture outcome, tokens, time and proof | Train small transparent models locally; do not add opaque telemetry. |

These are descriptive observations, not proof of causality. All policy changes therefore begin in shadow mode and are evaluated against fixed tasks.

## Stages

### S0 — deterministic admission and evidence gate

Before any learned decision, enforce project policy, scoped tools, lease, budget, quota, approval and device availability. Run zero-token actions first: inspect the latest failing check, test/evidence freshness, git diff size, device status and whether an acceptance criterion intrinsically needs hardware or a human.

If an unmet criterion is proof-bound and code/test evidence has not changed, do not call a repair model. Create a precise device/owner task and preserve the checkpoint. This directly addresses the observed repeated AlarmKit/device-proof loops.

### S1 — intake models

Use small local, interpretable models with abstention:

- `proof_need`: extend the existing device/owner classifier to classify every criterion as simulator-testable, device-testable, owner-observable, or blocked-by-external-state. Output calibrated confidence.
- `complexity`: ordinal classifier for small fix, bounded feature and deep change. Features: request size, affected-file estimate, prior failures, risk, platform, dependency/API terms and diff history.
- `change_likelihood`: predicts whether a further code change is likely to alter a failed criterion, versus an evidence/device action being required.

Unknown or low-confidence cases follow the current conservative full pipeline. These models never authorize a release, delete data or skip a required proof gate.

### S2 — context and evidence selector

Replace broad prompt assembly with a retrieval ranker that selects a fixed token budget of: relevant line ranges, failing-test excerpts, recent accepted lesson(s), matching evidence and API documentation. Its labels are whether the selected item was cited in the successful patch, verifier result, or later repair.

Use a two-pass design: lexical/RAG candidate generation, then a cheap learned ranker. Cache by `(commit, criterion, failure signature)`; invalidate on changed files, SDK/revision expiry or failed verification. The selector returns provenance and token count so it is debuggable.

### S3 — constrained multi-objective router

For each feasible `(specialist, provider, model tier, effort, workflow path)` action, estimate:

`utility = P(verified) × value(criteria) − λt × predicted_fresh_tokens − λw × predicted_wall_time − λo × P(owner intervention)`.

Eligibility, safety, pinned owner choice, quotas and budget remain hard constraints. `P(verified)` supersedes neither the existing deterministic score nor exact-bucket minimum support; it is blended only after calibration passes. Add separate quantile/robust regressors for token and wall-time predictions—do not infer cost from success probability.

Initially evaluate alternatives in **shadow mode**: persist their features and predicted utility but execute the existing route. Promote only when calibration, regret and safety metrics are met. During online learning, reserve a small, stratified exploration budget for near-tied eligible routes; never explore on high-risk/release work.

### S4 — bounded execution portfolio

Use the router’s chosen specialist as a short-lived executor with typed output and a stage-specific token/time cap. Prefer:

1. deterministic test/build/device tool action;
2. a cheap triage or retrieval call;
3. one focused executor call with selected context;
4. a stronger executor only when predicted gain exceeds its incremental cost.

Independent research or inspection can run in parallel, but only merge structured evidence. Keep the current session-continuation debug path only while `change_likelihood` remains high; otherwise reset to a focused diagnosis to avoid long-context drift.

### S5 — verifier ensemble and repair controller

Verification is the quality model, not a final prose review: compile/tests, static acceptance-evidence audit, independent QA, device run and owner check each produce criterion-level evidence. A learned repair controller chooses among `targeted repair`, `different specialist`, `deeper diagnosis`, `device/owner proof`, and `stop/escalate`.

It optimizes expected criterion closure per marginal token. Stop automatic repair when confidence that another code edit changes the failed criterion is below threshold, the same failure signature repeats, or the upper confidence bound on benefit is below remaining budget. Report the exact evidence gap rather than manufacturing progress.

### S6 — delayed labels, memory and training

The label is the final, commit-bound criterion outcome—not an agent self-report. Record intermediate labels separately (`compiled`, `tests_passed`, `QA_passed`, `device_passed`, `owner_confirmed`, `regressed_7d`). Attribute a repair to the prior candidate route only when it was the candidate commit; keep provider switch, device availability and human wait as censored variables.

Train from SQLite snapshots in a reproducible offline job. Store feature schema version, data cutoff, sample count, calibration statistics and policy version with every prediction. Keep the existing transparent logistic models as baselines; introduce gradient-boosted/monotonic models only if held-out evaluation materially wins and can export explanations. Roll back by changing one policy version, never by rewriting historical outcomes.

## Data contract additions

Additive schema changes only:

| Table | New purpose |
|---|---|
| `decision_features` | Immutable, redacted feature vector and schema/version for each S1–S5 decision. |
| `decision_predictions` | Candidate actions, predicted success/cost/time/intervention, confidence interval, selected/shadow flag and policy version. |
| `criterion_outcomes` | Commit-bound criterion state and each proof channel, including delayed regression outcome. |
| `model_runs` | Training cutoff, split, metrics, calibration, artifact checksum and promotion state. |
| `context_selections` | Candidate provenance, selected rank, token count, cache key and downstream outcome. |

Do not store raw prompts, secrets or private source text in model tables. Reference existing redacted IDs/hashes and existing RAG provenance.

## Evaluation and promotion

Use the existing fixed `bench` tasks plus a frozen replay set stratified by small fixes, features, device-bound work, failed builds and QA repairs. Compare adaptive Studio with the current Studio and a single-frontier baseline on identical commits, criteria and device availability.

Promote a policy only if, on a held-out sequential window:

- device-held / criterion-verified rate is non-inferior (one-sided margin 2 percentage points);
- median fresh tokens per verified criterion improves at least 20%;
- p90 wall time per verified criterion does not worsen more than 10%;
- owner interventions and post-merge regressions do not increase;
- calibration error, abstention and routing-regret thresholds are met per risk tier;
- proof-bound tasks show fewer model retries before a device/owner request.

Run canary at 10% of low-risk work, then 25%, then 100%; keep a deterministic kill switch that restores current routing immediately. Dashboard metrics: verified criteria/token, verified criteria/wall-minute, proof-bound retry count, cost prediction error, calibration, provider fairness/quota waits, and failure signatures by policy version.

## Delivery order

1. Add criterion-level outcomes and the proof-bound S0 stop; backfill from `evidence`, `failures`, `routing` and `spans`.
2. Add immutable feature/prediction logging and a read-only diagnostics view; no route changes.
3. Ship S1 proof/change-likelihood with conservative abstention and shadow evaluation.
4. Ship S3 token/time predictors and utility router in shadow mode; validate against benchmark/replay.
5. Canary the repair controller, then context ranker. Keep each stage independently reversible.

## Consequences

This design reduces calls that cannot create the missing proof, spends strong-model tokens where measured marginal value is high, and preserves the Studio’s deterministic safety boundaries. It adds disciplined data contracts and evaluation work; until the benchmark contains matched single-agent results and enough delayed device labels, it must remain a proposed/shadow policy rather than an automatic claim of superiority.
