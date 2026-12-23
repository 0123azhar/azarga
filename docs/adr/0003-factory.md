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
2. **Only the studio's code pushes, opens and merges.** It is all in one folder, runs under one lease and is audited. Agents have no push, no merge and no commit. They can still file an issue or write a comment. GitHub shows both under the owner's name, because the token is the owner's, so the studio leaves out labels, adds a hidden mark and never takes such text for an order.
3. **What is merged is what was checked.** A pull request merges only while it contains the current base branch. When the base has moved, the studio takes it in and runs the checks again before it merges. That holds without any hosted CI. When the repository has CI, its checks have to pass too. The studio looks for the passing result of the very commit that it merges, or of one from which only documents differ, and asks the owner when there is none. Tests that the reviewer adds after the checks are a new commit too, so the checks run again with them. One gap is GitHub's: a merge can name the head commit but not the base commit. The studio looks right before the merge and again after it, and reports a base that moved in between. A commit goes to GitHub when the work that made it is finished, when the review of finished work has seen it, or when it only takes the base branch in and finished work came on top. Any other comes from a run that was rejected, cancelled or cut off, or from somebody's own hand. It stays on the Mac, and so does everything after it. The pull request waits as long as work items have unsent commits there. A lone file that a check or a person left behind does not hold it up.
4. **The decision is one pure function** (`MergeDecision.next`). It reads the pull request and returns one next step, and every rule has a test.
5. **The owner's word covers exactly one change.** The request to merge is an ordinary approval, bound to the repository, the pull request and the commit. A correction asks again, however small. Taking in the base branch does not, as long as git did it alone: then the merge commit holds exactly what `git merge-tree` makes of the two.
6. **Text from outside is not an order.** Only issues and reviews of the owner, members and collaborators start work. An issue that somebody else wrote waits, also when it has the label, until the owner has read it on the Mac. A web page has too many ways to hide text to filter them all, so the studio shows the owner the very text that the agents would get, and a code stands for it. When the issue changes before the owner's yes arrives, the code no longer fits and nothing starts.
7. **Some changes always need the owner**, also in `auto`: CI workflows, agent instructions, the files in the app's `factory.protected` policy, and work whose review left findings open. A second opinion settles nothing: when a review approves the same code that an earlier one has rejected, the earlier finding stays open for the owner. A change that answers it, approved by a review that was told of it, closes it.
8. **What no review has approved needs the owner too.** For each commit the studio looks for the yes of the review of the very work that made it, and that work has to be finished. A merge that only takes the base branch in needs none. Whatever does not fit, a commit by hand, a step that ran without its review, work that was cancelled and came along with a later item, ends in a question and not in a merge. The list says what may pass, not what must not, because nobody can list all of the latter. In `auto` a small fix gets a review as well.
9. **Every loop ends.** After `factory.max_rounds` corrections, or when somebody else pushed to the branch, the pull request is the owner's. A step that fails is tried again every round, and the owner hears about it once, after ten rounds. A pull request that waits for the same thing for more than an hour is reported once too.
10. **Nothing innocent is taken back, and nobody's commits are deleted.** A merge is reverted only for a check that the push to the base branch started, that passed on the commit before and fails on the merge, and that the newest commit has not mended. While nothing came after the merge, the way back restores a state that has passed, so it goes in at once; later it is a new combination, which is made anew when the base branch moves, waits for its own checks, and stays out when somebody has mended the base branch meanwhile. Unless the check that failed passes on it, it is the owner's. A branch is deleted only when all of it went out with the pull request or is on the base branch. Work that was finished after the merge goes on in the next pull request, and so does what a commit by hand had held back once the item runs again.

## Not built

- Hosted sandboxes, a web dashboard, Slack and Linear: they need paid services or a server. The Mac app, the phone chat and remote access already show and steer the work.
- A new pipeline step or a second scheduler: a correction is an ordinary work item on the same branch.
- Comments on issues: the pull request links the issue, and closing keywords close it.
- GitHub's merge queue and rebase-only repositories. A queue checks the combination itself, and a rebase leaves no single commit to watch or to take back. Such a pull request, or a way back, is handed to its owner.

## Consequences

- An app needs the studio's separate copy and a GitHub remote. With the shared folder the studio would switch branches under the owner's hands.
- Two items that change the same lines meet at the second merge, not earlier. That costs one correction, and items stay independent of each other.
