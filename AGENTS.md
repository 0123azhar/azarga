# Working on azarga with an AI agent

Read this first. It holds what earlier sessions had to find out, so that you need neither the whole source nor your own helper scripts.
[CONTRIBUTING.md](CONTRIBUTING.md) has the rules for a change, [studio/README.md](studio/README.md) the parts and the settings.

`studio` below is the command line of the app: `~/Applications/Game Studio.app/Contents/MacOS/studio`, or `studio/app/.build/debug/studio` after
`swift build --product studio` in `studio/app`. Every command prints `OK:` or `FAIL:` first and exits with 0 or 1.

## Begin and end a session

- `studio handoff` shows what the last session left: state, next steps, traps. `studio handoff --write -` takes yours from stdin. Write it before
  you stop, and early when a limit is near: `studio usage --pool claude --stop-at 97` fails once a window of the plan has that much used.
- `studio call studio_overview` says how the studio, its apps and its work stand.

## Do not write these helpers again

| You want to | Command |
|---|---|
| find code | `studio outline Sources/StudioCore DB.kvChange`: the source of one declaration. `studio outline FILE`: its declarations with lines |
| change code by exact text | `studio edit FILE` with blocks `<<<<<<<` / old lines / `=======` / new lines / `>>>>>>>` on stdin, all or nothing. Several files at once: `studio edit`, each block begins with `<<<<<<< path/to/file` |
| know that a test proves the change | `studio red "swift test --filter ThingTests"`: takes the changed sources out, runs it, puts them back. `--base main` for a branch |
| use a tool as an app or an agent would | `studio call` lists them, `studio call app_ui '{"app": "x", "action": "view"}' --save DIR` uses one, `--role engineer --project x` as an agent |
| test a sequence of tool calls | `studio call --steps FILE`: a JSON list of `{tool, args, expect}`; examples in `studio/app/Tests/Live` |
| understand a work item | `studio show 29`: criteria, review findings, checks, commits, end of the log on one page |
| know what keeps going wrong | `studio diag patterns`, then `studio diag brief ID`; after the fix `studio diag handled ID "what was changed"`. `studio diag time`: where the hours go |
| know what the studio is connected to, and whether it works | `studio connections`, `studio connections check [ID]` starts them, `repair ID` writes an app's entry again. An API key is only for the owner to set |
| see a page of the window | `studio page diagnostics/patterns --save FILE.png`: drawn in the background, nothing comes to the front. A build draws its own: `swift build --product StudioApp` |
| know what is on an iPhone or iPad | `studio device`: is it ready, does a Mac show its screen (then its microphone is silent). `studio device files APP`, `studio device fetch APP FILE --device NAME`: how long and loud a recording is, what a `.plist` holds. `studio device crashes APP`. All read only |
| look for faults in an app's code that tests do not show | `studio audit APP`, and `--commit C` to see it before and after a fix |
| know how an earlier session did something, or where its time went | `studio session` lists them, `studio session ID` sums one up, `--search TEXT` finds the command, `--calls 40-45` shows calls in full |
| wait for work | `studio watch 29`: returns when the item needs somebody, or after 9 minutes with FAIL; then run it again |
| try something without touching the owner's data | `studio scratch new APP` (copy) or `studio scratch new --simulator iphone` (sample app, own simulator), then `studio scratch remove NAME` |
| use the window of a Mac app | `studio window "Game Studio" tap "Settings" --save FILE`; impossible while the Mac's screen is locked |

Never write to `studio.db` yourself, and never answer an approval or an owner's check for the owner.

## Where things are

`studio/app/Sources/StudioCore/<Feature>` with the tests in `studio/app/Tests/StudioCoreTests/<Feature>`:

| Folder | What is in it |
|---|---|
| Work, Factory | projects, work items, the workflow, decisions, proofs, experts and their prompts |
| Models | providers, routing, quota |
| Apple, AgentAccess | builds, tests, devices, simulators; the tools that agents get, the drivers of apps |
| Surfaces | CLI (`Workbench.swift`: the commands above), MCP servers for agents (`MCPServer`) and the owner (`OwnerMCP`), remote access |
| Knowledge, Diagnostics, Repository, Composition | guide, search, handoff; triage, failure patterns, where time goes, replay, scratch; git; database, settings, set-up |

The window is in `Sources/StudioApp`. The toolkit for Claude Code and Codex is `plugins/game-studio`.

## Check a change

```sh
cd studio/app
swift test --filter WorkbenchTests     # while you work
./check.sh pinned                      # all tests, in several processes side by side. In the background, output to a file. It can run beside toolkit
./check.sh toolkit                     # the plugin
./check.sh simulator                   # after a change of a driver: taps, text and scrolling on a trial iPhone and iPad
./check.sh private                     # before you publish: no names, devices or home folders of the owner
```

- A new command or tool needs its entry in `Guide.catalogue` and in the fixtures: `STUDIO_WRITE_FIXTURES=1 swift test --filter ContractTests` writes
  them. Read the diff.
- With a changed SwilChain: `SWILCHAIN_PATH=<its checkout> swift build`. After a release of it, change the version in `Package.swift`, then
  `rm Package.resolved && swift package resolve`.
- `pinned` and `toolkit` remember the commit's files that passed. `release.sh` does not run them again for the same files, so check the last commit of a
  branch; a merge without other changes has the same files.
- A release: raise `version` in `plugins/game-studio/.claude-plugin/plugin.json`, merge, then on `main` `studio/app/release.sh NOTES.md --install`.

## Traps

- **The external disk is slow**: `--scratch-path` on the internal one builds three times as fast. `STUDIO_BUILD=<that folder> ./check.sh pinned` uses it, too.
- **`swift test` locks the build folder**: a second one waits for the first. `swift build --build-tests`, then `./parallel_tests.py LOG --filter 'A|B'`.
- **A cause is a guess until a command shows it.** A silent recording was blamed on iPhone Mirroring for an hour; it was Device Hub, and `studio device` says so.
- **A file has at most 1,000 lines**, stored state changes in a transaction (`DB.kvChange`), a closure that returns `JSON?` never says `cond ? nil : x`:
  `SourceRulesTests` checks these.
- **A checkout below `/tmp` fails the sandbox tests**: agents may write there.
- **zsh**: `$CMD` with spaces is not split into words (use a function), a pattern without a match ends the command (quote `--include='*.swift'`),
  `status` cannot be assigned.
- **`command | head` ends the command early.** Write a long output to a file and read its end.
- **The app's own processes** (`studio run`, `studio mcp`) use the installed program: replace it only while `studio watch` says that nothing runs.
- **A device's screen that is locked** ends a test on it, and a locked Mac hides all windows. The simulators go on.
- Tests on a real iPhone or iPad only with the owner's consent: they run inside the owner's app, on the owner's data.

This repository is public. No names of private apps ("pilot app"), devices or people, no home folders, no keys, in code, tests, commits, pull requests.
