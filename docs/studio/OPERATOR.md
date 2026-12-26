# Studio operator guide

`studio …` is the command line inside the app (`~/Applications/Azarga.app/Contents/MacOS/studio`), or `studio/app/.build/release/studio` in a checkout; `studio help` lists every command. Each command prints one `OK:` or `FAIL:` line, then at most 20 lines.

## Start and stop

| Step | Command |
|---|---|
| Health check (makes no provider calls) | `studio doctor`. It ends with `FAIL` when a required tool is missing, or one that an active app needs, like the iOS Simulator for an iPhone app; the first line names the command that installs it |
| Run the scheduler (foreground, owner decision 1) | `studio serve`. Stop it with Ctrl-C. On the next start, items that were running are requeued and resume from their checkpoints. |
| One scheduling round only | `studio run`, or `studio run --drain` to keep going until nothing can run |

## 1. Queue work

```
studio enqueue <project> product|feature|fix|qa|release "<title>" [--payload '{"instructions": "...", "acceptance": ["..."]}'] [--priority 1]
studio bundle --prefix com.yourname                 # once: what the identifiers of your apps start with
studio new <name> --platforms ios,ipados,macos --parent ~/Developer
studio adopt <repo> "<Name>" --kind app|game        # the studio works in a worktree on branch studio/<slug>
```

From GitHub: `studio factory <project> --mode trial`, then label an issue `factory`. The studio opens a pull request for it and asks you before the merge; `studio factory <project>` shows where each one is. See "Factory" in studio/README.md.

What each kind runs:
- **product:** market research → second opinion → plan → build → verify → independent QA → package → approval gate.
- **feature:** build → verify → QA. With `"plan": true` in the payload it starts with a plan.
- **fix:** build → verify → QA. A small, low-risk one takes the quick path: one agent and the studio's checks, and QA only when you gave acceptance criteria.
- **qa:** QA only.
- **release:** package → approval gate.

## 2. Check projects and provider usage

```
studio status [--project P]          # work, stages, blockers, pending approvals
studio usage [--refresh] [--pool P]  # Claude and Codex usage by window, labelled provider-reported / estimated / manual / stale / unavailable
studio usage --stop-at 97            # FAIL once a window has that much used, for an assistant that must stop in time
studio show 29                       # one work item on one page; `studio watch 29` waits until it needs somebody
studio handoff                       # the note of the last assistant for the next one; --write leaves a new one
studio quota-set codex_sub seven_day 84   # enter a number you read in an app yourself
studio workspace P                   # writes the VS Code workspace and prints `code -n …`
studio folder P --moved PATH         # you moved the app's folder; `studio doctor` says when a folder is missing and where it may be now
studio chat P claude|codex           # the project's dev chat: `claude --resume <id>` or `codex resume <id>` (run in the printed folder)
```

`studio models` changes the routing (provider, model and effort per tier and specialist); see studio/README.md. To change a quota reserve, ask the Studio agent: "keep 30% of the weekly window for me" (owner tool `set_quota_reserve`).

For one work item's actual spend, run `studio diag cost N` (or `studio_diagnostics` action `cost`). It reports fresh/cached/output tokens and provider-reported dollars by node, provider/model and round. `studio diag triage` includes the seven-day tool failure rate and real failure reasons; the target is below 10%. QA has a separate 400k-fresh-token default cap (`node_token_budget.qa`) so repeated QA stops with the unresolved finding instead of exhausting the 1.5M item cap.

Repeated symptoms are not complete on simulator proof. When the Studio links earlier completed items, it requires a `git log -S`/`-G` history search, a regression test shown failing before the fix, and real-device or owner proof that upgrade cleanup removes every pending request and stale state left by old builds. Until that last proof exists, the item says **needs your check**. The second report is routed one tier higher, and a proven root cause is saved as a lesson. Every QA after the first uses the previous report and only the repair diff at the mid tier (`qa.recheck_tier`); out-of-scope findings become follow-up suggestions instead of failing the item, and after two QA runs (`qa.max_rounds`) with automated proof complete the proof gate takes over. **Run this step** (owner tool `run_work_step`) re-runs a step on the same item, keeping its history; pause a running item first.

## 3. Benchmark the role pipeline

Edit the generated fixed tasks once, then keep them unchanged:

```
studio bench tasks
studio bench start P ui --mode studio
studio bench start P ui --mode single --provider claude
studio bench mark <run> held|broke
studio bench report
```

Repeat both modes for `device` and `feature`. Run queued Studio items with `studio run --drain`; single mode runs immediately and requires a clean project checkout. Mark each result only after trying it on the device. The report is one table comparing tokens, wall time, owner interventions, tool failures and whether the result held. A ratio between the two counts from three finished runs of each on, and only when their ranges do not overlap; until then the report says so. Results are bounded to the newest 50 by default under `$GAME_STUDIO_HOME/bench/`.

## 4. Respond from your phone

1. **One-time setup:**
   1. Run `claude` once in `~/.game-studio/studio/assistant` and accept the workspace trust dialog and its MCP servers.
   2. Start the assistant: `claude remote-control --name studio-assistant --spawn same-dir` (leave it running).
   3. In the Claude app, allow notifications.
   4. In Claude Code, run `/config` and turn on **Push when Claude decides**.
2. **From the phone:** open the `studio-assistant` session in the Claude app and ask for status. It can read status, usage, notifications and pending approvals for each project, and it pushes blocking items.
3. **Remote approvals remain code-hidden and digest-bound.** A paired owner can approve through MCP or the JSON API; the service reads the local one-time code internally and audits the remote channel. `studio approve ABCD-EFGH` (or `--deny`) remains available on the Mac.

## 5. Recover a run

| Situation | What to do |
|---|---|
| Item `blocked` (device locked, QA findings that need you) | Read the blocker in `studio status`, fix the cause, then `studio resume --work N` (also after pausing a blocked item: resume starts a fresh check). For device steps: unlock the device, then `studio device-check P [--device "<name>"]` (one attempt per device, never looped) |
| Item blocked for any reason (token budget, failure) but you already tested it on the device | `studio decide` (or the Mac app / owner tool `decide`) offers **Works / Still fails / Fails ACn** whenever a criterion lacks owner or real-device evidence. If your answer completes the proof the work closes at the zero-token gate (no device run or model audit); a failure goes to the debug loop. |
| Item `blocked` because a merge or rebase is not finished in the app's folder | Finish or abort it there, then `studio resume --work N` |
| The studio undid an agent's changes and you want them, or an edit you made meanwhile | The item's activity log (`studio diag log work:N`) names the commit; `git -C <folder> restore --source=<commit> -- <file>` brings a file back. The newest 20 per app are kept |
| Item `waiting_quota` | Nothing to do: it starts again when a provider has room. Or switch providers by changing the routing rules |
| A provider's sign-in ended | The other provider takes over. While that one has no quota left, the item waits and the studio asks you once a day to sign in again. Without another provider the item is `blocked`: sign in again, then `studio resume --work N` |
| Item `failed` after 3 attempts | `studio status` shows the reason, the `failures` table of the database the whole record. Fix the cause, then `studio resume --work N` |
| The studio process died | Start `studio serve` again; the work resumes from its checkpoint and reuses finished agent steps |
| Pause or cancel | `studio pause|resume|cancel --work N`, `--project P`, or `pause --all` |
| Integrity check | `studio audit-verify` (hash-chained audit log); `studio audit-export FILE` writes it as JSON lines |

## 6. Authorize a release

1. A `release` item, or the end of a `product` item, writes `store/listing.json` and a manifest under `~/.game-studio/studio/artifacts/<project>/w<N>/release-<version>-<build>.json`. The manifest records the commit, build, SDK, tested devices, evidence by kind and unresolved issues.
2. The gate asks for your approval for exactly that bundle id, version, build, commit and listing revision. The code is in `outbox.md`.
3. `studio approve <code>` requeues the item. The release step re-checks the approval against the current state and refuses if anything has changed since (even one docs commit).
4. **Studio releases are currently dry runs.** Connecting an Apple account verifies and stores the key for explicitly run `gs` release scripts, but does not enable automatic Studio uploads. Automatic TestFlight upload is deferred until the live path has been validated end to end. Connect with `studio apple connect --issuer <issuer id>`; `studio apple status` re-checks the key and `studio apple disconnect` forgets it.
