# ADR-0004: The harness is measured in minutes, too

- Status: accepted, 2026-12-25.
- Scope: `TestRuns`, `Workflow.runChecks`, `Spans` in `studio/app/Sources/StudioCore`.

## Context

Six work items of a small iPhone app took a day. Their records (`spans`, `evidence`) say where it went:

| | minutes |
|---|---|
| Runs of the six items | 385 |
| of these: agents at work | 167 |
| of these: tests that agents ran | 67 |
| Checks and device runs of the studio | 32 |
| Waiting inside a run (paused, or out of quota) | 156 |

Between the runs the items waited for hours, most of all for their owner.

A test run in the simulator took 45 seconds, and its tests 12. `xcodebuild` spent 20 seconds on collecting diagnostics that nobody read. Agents ran every test
to see one, twice in each repair, and the studio ran them again on the same code, one platform after the other.

## Decision

1. **A check runs once for each state of the code.** The studio takes over an agent's full run on exactly the same files, in the same run of the item, with the same
   Xcode. The studio's own tool has recorded it, so it is not the agent's word. Asking for the checks again starts a new run, which takes nothing over.
2. **Agents run the tests at hand** (`apple_test` with `only`). Such a run is kept as `some-tests` and proves nothing about a change.
3. **Platforms are checked side by side** on a Mac with 16 GB or more, the checks of one platform one after the other. The last check to end says nothing about the
   others, so every check of the last round has to pass.
4. **No diagnostics, and a limit of two minutes for one test** (`xcode_test_s`). A test that hangs is named instead of ending the whole run after ten silent minutes.
5. **Finished work that waits for its owner is called that,** not "blocked".
6. **`studio runs` says how many minutes an item takes and how much of that is tests**, and an item's progress line says where its own time went. A change of the
   workflow is judged by these, by the defects found, and by the tokens.

Measured on that app: a simulator run 53 → 24 to 36 seconds, one test class 7 seconds, the studio's checks after an edit 40 → 23 seconds.

## Not done, and why

- **Device run before the review.** The review sent four of the six items back and the device run three, so the other order saves next to nothing. Five of the six repairs
  after a device run were due to tests that relied on an empty app, on files of the repository or on one screen size. Builder and reviewer now hear that rule first.
- **Repairs in the builder's session.** They start 49 seconds sooner, but read twice the fresh tokens, and there are only two of them to compare with.
- **No review for small changes.** The reviews took 38 of 385 minutes and found the worst defects, such as entries that got lost.
- **Several items of one app at a time,** each in its own worktree. It would shorten a queue, not an item. Open.
