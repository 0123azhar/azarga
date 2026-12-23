# ADR-0003: Factory — from ticket to merged pull request

- Status: accepted, 2026-12-23.
- Scope: `studio/app/Sources/StudioCore/Factory`. Manual: "Factory" in [studio/README.md](../../studio/README.md).

## Context

The studio could already plan, build, check, review and prove a change. Both ends were manual: somebody had to type the ticket in, and somebody had to bring the finished commits to GitHub, follow the pull request and merge it. The aim is that of [marshal-factory-v2](https://github.com/ski043/marshal-factory-v2) (MIT): label an issue, come back to a finished pull request, watch it happen if you like. That project runs on hosted sandboxes, Postgres and a web dashboard. The studio keeps everything on the owner's Mac, on the plans the owner already has, so it borrows the behaviour and not the infrastructure.

## Decision

**One loop, three modes per app.** `off` (the default), `trial` (the studio opens pull requests, the owner merges each one) and `auto` (the studio merges what holds up).

```text
issue with the label ─► work item ─► its own branch ─► pipeline: build, checks, QA, proof ─► pull request
                                          ▲                                                      │
                                          └── checks fail · changes requested · conflict ◄───────┤
                                                                                                 ▼
                         main turns red ─► revert ◄── merged ◄── on top of main and checked there ┘
```

1. **One branch per item, made from the base branch as GitHub has it.** It is a real branch (`factory/12-dark-mode`) in the studio's own worktree, so a pull request holds one item and nothing else, and the owner can look at it or take it over with plain git.
2. **Only the studio's code writes to GitHub.** Agents still have no push, no merge and no commit. All of it is in one folder, runs under one lease and is audited.
3. **What is merged is what was checked.** A pull request merges only while it contains the current base branch. When the base has moved, the studio takes it in and runs the checks again before it merges. That holds without any hosted CI. When the repository has CI, its checks have to pass too.
4. **The decision is one pure function** (`MergeDecision.next`). It reads the pull request and returns one next step, and every rule has a test.
5. **The owner's word covers exactly one change.** The request to merge is an ordinary approval, bound to a digest of the repository, the pull request and the content of the change. A correction asks again. Taking in the base branch does not.
6. **Text from outside is not an order.** Only issues and reviews of the owner, members and collaborators start work. An issue that somebody else wrote waits, also when it has the label, until the owner takes it by name.
7. **Some files always need the owner**, also in `auto`: CI workflows, agent instructions and the files in the app's `factory.protected` policy.
8. **Every loop ends.** After `factory.max_rounds` corrections, or when somebody else pushed to the branch, the pull request is the owner's.

## Not built

- Hosted sandboxes, a web dashboard, Slack and Linear: they need paid services or a server. The Mac app, the phone chat and remote access already show and steer the work.
- A new pipeline step or a second scheduler: a correction is an ordinary work item on the same branch.
- Comments on issues: the pull request links the issue, and closing keywords close it.

## Consequences

- An app needs the studio's separate copy and a GitHub remote. With the shared folder the studio would switch branches under the owner's hands.
- Two items that change the same lines meet at the second merge, not earlier. That costs one correction, and items stay independent of each other.
