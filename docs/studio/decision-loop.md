# Studio decision loop

Source of truth: `Workflow.nodes` in `studio/app/Sources/StudioCore/Work/Workflow.swift`. Each step returns the next step's name, or nil to stop. Update this file whenever a transition or limit changes.

```mermaid
flowchart TD
  start((work item)) -->|product| research
  start -->|feature + plan| plan
  start -->|feature / fix| build
  start -->|small fix| quick_fix
  start -->|qa| qa
  start -->|release| package
  research --> decide{decide: second opinion}
  decide -->|go| plan
  decide -->|no-go| stopped([stopped, decision recorded])
  plan --> build
  quick_fix -->|checks pass| done([done])
  quick_fix -->|checks pass with explicit acceptance criteria| qa
  quick_fix -->|failed, retries left| quick_fix
  quick_fix -->|blocked or failed N times| build
  build --> verify{verify: build + tests}
  verify -->|pass| qa
  verify -->|pass, only the base branch came in| done
  verify -->|fail, check rounds left| debug
  verify -->|fail, rounds used up| give_up([give_up, blocked])
  debug -->|fix, pass or fail| verify
  debug -->|no fix summary or no diff| unresolved
  debug -->|no fix, from checks| give_up
  qa{independent QA} -->|pass / only proof gaps / cached verdict / round cap + proof complete| gate_acc
  qa -->|P0/P1, fix rounds left| debug
  qa -->|same findings, rounds used up, or last fix changed nothing| unresolved
  qa -.->|out-of-scope findings| followups[[suggest_work follow-ups]]
  gate_acc{acceptance_gate: proof ledger} -->|check, test that QA added or observed behavior fails| debug
  gate_acc -->|real device needed, once per commit| device
  gate_acc -->|agent-made proof, once per commit| audit
  gate_acc -->|proven: product / release| package
  gate_acc -->|proven: feature / fix| done
  gate_acc -->|only a person can prove the rest| owner([blocked: owner verification])
  device -->|pass or blocked| gate_acc
  device -->|fail| debug
  audit --> gate_acc
  unresolved[qa_unresolved: failure records + notify] -->|product / release| package
  unresolved -->|other kinds| owner
  package --> gate{owner gate}
  gate -->|approved| release([release, upload])
  gate -->|denied or prepare-only| stopped
  owner -.->|studio resume| verify
  owner -.->|blocked on QA findings| qa
  owner -.->|blocked on verification| gate_acc
```

The first-version suggestion is a feature: it starts at build and QA checks the owner's brief. The separate product suggestion adds market research, a second opinion, a plan and packaging. The owner sees every outstanding quick check at once, so one answer can settle the whole list for the candidate commit.

**Run this step** in an app's flow window runs a step that an item skipped, and the steps after it again. The owner tool `run_work_step` and the Studio agent do that from any step. Earlier results stay in the item's history. A step that lacks what an earlier one makes goes back to it first: decide to research, gate and release to package.

**The owner changed it meanwhile.** An item that you stop goes on at the step it was in, and that step starts again. First, the studio compares the item's changes with what git has now (`Workflow.takeNotice`):

- You corrected something that the studio had committed for the item, or a test that QA had just written: it goes back to verify, and then to QA. This also holds after QA's verdict.
- Nothing is left of what the studio had committed: the item goes back to quick_fix or build.
- Nothing is left of what an agent had changed and nobody had committed: the agent does the step again.

None of this uses up a fix round, and commits of other items do not count. An item that had ended after QA keeps its place when you answer it or ask for another try, because your word is about the code as it is now.

## Around the pipeline: the factory

With the factory on, a finished item goes to GitHub. `FactoryRound` looks at each open pull request once a minute and does the one step that `MergeDecision.next` names. The rules, first match wins:

1. Merged or closed by somebody: done.
2. Somebody else pushed to the branch, it goes into another branch now, or the owner said no: it is the owner's.
3. Conflict, failed check, or changes requested on the current commit (a review, or a comment that starts with `/fix`): back to the agents as a work item on the same branch.
4. Something is undecided (a check runs or was stopped, green checks were seen only once, a draft, a required review, work on it that runs again): wait. The owner hears about a wait of more than an hour, once.
5. Trial mode, a protected file, an open finding of the review, or a commit that the review of its own work has not approved (`Factory.unseen`): ask the owner, once per change.
6. The base branch has moved: take it in and run the checks again (starts at verify; QA has already seen the change).
7. Merge, after one more look at the mode, the pause and the base branch. In auto mode the merge commit's checks are watched until all have ended. When one that passed on the commit before fails now, and the newest commit of the base branch does not pass it again, the merge is taken back with a pull request of its own. That one goes in at once while the base branch is still at the merge commit, and waits for its own checks otherwise. It is made anew when the base branch moves again, stays out when the newest commit passes, and is the owner's when no check runs on it.

What goes out is decided per commit (`Factory.stray`): the work that made it is finished, or the review of finished work has seen it, or it only takes the base branch in and finished work came on top. While the branch holds any other commit, nothing after it is sent, and the pull request waits.

## What stops each loop

Every cycle has its own limit, so a stuck item ends with the owner instead of burning tokens.

| Loop | Limit | Exit when reached |
|---|---|---|
| verify → debug → verify | `debug_rounds` | Check rounds (`debug_round − qa_fix_round`) used up → give_up, failure recorded. |
| qa → debug → verify → qa | `debug_rounds` (`qa_fix_round`) | Separate budget for QA findings and proof failures; also ends early on repeated blocking findings or a no-op fix → qa_unresolved. |
| debug, no change | 1 round | No fix summary or no diff: not counted, never re-runs verify/QA on the same commit (work 22 looped QA 17x). |
| qa re-runs | `qa.max_rounds = 2` | With automated proof complete, skip QA and go to acceptance_gate (work 23 ran QA 6x on opus). |
| qa cost | `qa.recheck_tier` | Re-QA reviews only the diff since the last report, at standard tier, no full suite. |
| acceptance_gate → device / audit | once per commit | Results stored with the candidate SHA; never repeated for that commit. |
| quick_fix retry | `small_fix.fails_to_escalate` | Revert, then the full pipeline takes over at build. |
| owner reopen | resets counters | `studio resume` clears `qa_runs` and `qa_fix_round`, giving full budgets. The next review is told what the last one has found. |
| pull request → correction → pull request | `factory.max_rounds` | It stays open and is the owner's. Taking in the base branch does not count. |
| a step that GitHub refuses | none, once per round | The owner hears about it after ten rounds, once; an app that cannot be reached, after an hour. |
| scheduler restart → same step cut off again | `max_attempts` | An item whose run is cut off again before it finished a step counts as a failed attempt; it fails like any other, and the other items go on. |
