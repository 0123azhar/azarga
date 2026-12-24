# azarga

azarga is an autonomous product studio for Apple-platform apps and games, plus the **game-studio** toolkit for Claude Code and OpenAI Codex. It is MIT licensed ([LICENSE.txt](LICENSE.txt), [NOTICE.md](NOTICE.md), [TRADEMARKS.md](TRADEMARKS.md)). This is a source preview. Contributions are welcome ([CONTRIBUTING.md](CONTRIBUTING.md)), and security reports go through [SECURITY.md](SECURITY.md).

**About the names.** azarga is the project's name. The Mac app it builds is called **Game Studio** (`Game Studio.app`, bundle identifier `local.game-studio.app`). That is the name you see in Applications, the Dock and the menu bar. Its command line is `studio`, the toolkit's marketplace is `game-producer`, and it keeps its data in `~/.game-studio`. These names predate azarga and are kept on purpose, so existing installs and their data keep upgrading in place.

## Quickstart

You need macOS 14 or later, a Swift 6 toolchain (Xcode or the Command Line Tools) and Python 3.11 or later for the toolkit check. The `python3` that comes with Apple's developer tools can be older (Xcode 27.2 ships 3.9.6). The toolkit check then stops with a message naming the version it found, so install a newer Python first (for example from python.org or Homebrew).

### 1. Try it without any account (Sim)

The `Sim` provider stands in for Claude and Codex. It needs no account, makes no network calls to a model and spends no tokens. A throwaway `GAME_STUDIO_HOME` keeps your real `~/.game-studio` untouched.

```sh
cd studio/app
swift build                                   # first build fetches the pinned SwilChain release
export GAME_STUDIO_HOME="$(mktemp -d)"        # throwaway Studio home
.build/debug/studio soak --seconds 30         # simulated apps and work items with injected faults
cd ../.. && studio/app/check.sh pinned && studio/app/check.sh toolkit   # the full test suites, also on Sim
```

`soak` prints a line such as `OK: soak 30.4s, 190 rounds, 12 restarts`, followed by its invariant checks. It needs an empty home, so export a new `GAME_STUDIO_HOME` before running it again. The two checks each end with an `OK:` line.

### 2. Use it with real agents

Real work runs through the Claude Code or Codex command line that you sign in to yourself. Studio never asks for your password or API key, and agent work uses your own plan's quota.

1. Install and sign in to Claude Code (`claude`), the [Codex CLI](https://github.com/openai/codex) (`codex`) or both.
2. Build and install the app. It runs the tests first and installs `Game Studio.app` in `~/Applications`:
   ```sh
   studio/app/build_app.sh --install
   ```
3. Check readiness, then open **Game Studio**:
   ```sh
   ~/Applications/Game\ Studio.app/Contents/MacOS/studio doctor
   ```
   `doctor` makes no provider calls. It checks that `git` and at least one agent CLI (`claude` or `codex`) are there, that your active apps have what they are built and tested with (Xcode, and the iOS Simulator for iPhone and iPad apps: `xcodebuild -downloadPlatform iOS`, about 9 GB), that Studio's audit chain is intact and that Studio can use the folder of every active app, and it lists your providers, notification channels, sandbox state and Studio home. VS Code's `code` command and the GitHub CLI are reported but optional. It ends with `OK` only when all of that is fine. One agent CLI is enough; the other is then listed as `MISSING`. It does not check sign-in, so an installed but signed-out CLI still counts as found.
4. Create an app from **Home**, or run `studio new <Name> --parent ~/Developer`. Set your own identifier prefix first (`studio bundle --prefix com.yourname`, or the field in **Add app**): Apple does not let an app's identifier change after the first upload. Studio asks before every upload or release.
5. Optional: let it work through your GitHub issues. Turn on the **Factory** on the app's page and label an issue `factory`; it comes back as a pull request ([how it works](studio/README.md#factory-from-ticket-to-merged-pull-request)).

Optional: run `studio/app/embed_model.sh` once for semantic search. It downloads an MIT-licensed embedding model (see [NOTICE.md](NOTICE.md)).

For the toolkit alone, without Studio, see [Install](#install-once-per-machine) below.

### Updating

This is a source preview, so there is no automatic updater. Two update paths are supported:

- **Rebuild from source (recommended):** `git pull`, then `studio/app/build_app.sh --install`. It runs the tests first, keeps the previous app in `~/.game-studio/backups/previous-app` with a copy of its data, and leaves your data in `~/.game-studio` in place. `~/.game-studio/backups/restore_app.sh previous` puts the previous app back, and `--data` its data too.
- **Manual DMG install:** on a Mac with the source, `studio/app/build_app.sh --package` makes `dist/Game Studio.dmg`. On the other Mac, quit Game Studio, drag the new app over the old one in Applications and open it. No official DMG is published yet. A self-built DMG is ad-hoc signed, so macOS asks you to allow it once (see [studio/README.md](studio/README.md)).

Versions with the `studio aimem` command could install a background service and a Codex hook, and an update leaves both behind. If you ran `studio aimem install`, remove them once: run `launchctl bootout gui/$(id -u)/com.ai-shared.aimem`, delete `~/Library/LaunchAgents/com.ai-shared.aimem.plist`, and delete the `SessionStart` hook that ends in `aimem context` from `~/.codex/hooks.json`. Your files in `~/.ai-shared` stay.

## About the toolkit

A Claude Code plugin marketplace with one plugin, **game-studio**. It takes a game from idea to release (Steam, macOS, iOS, iPadOS) using specialist agents. It keeps each project's progress separately, and it is built to use few tokens.

The game code lives in its own repository. This repo holds the agents, skills, scripts and templates, plus the **Studio** Mac app and CLI that builds apps and games autonomously (see [studio/README.md](studio/README.md)).

It works in both **Claude Code** and **OpenAI Codex**. All progress is stored in files, so when one tool runs out of quota you can open the same game folder in the other tool and carry on.

## Using the SwilChain framework

SwilChain is the Swift agent framework Studio is built on: thirteen SwiftPM libraries for macOS 14+ (models, tools, MCP, retrieval, memory, tracing, state graphs and A2A). It lives in the repository [0123azhar/swilchain-public](https://github.com/0123azhar/swilchain-public), whose README shows how to add it to a package, and Studio pins its release in `studio/app/Package.resolved`. To change both together, see "Developing the studio" in [studio/README.md](studio/README.md#developing-the-studio).

## Install (once per machine)
Claude Code:
```
/plugin marketplace add /path/to/azarga               # or: /plugin marketplace add 0123azhar/azarga
/plugin install game-studio@game-producer
```
Codex (re-run after every toolkit update):
```
python3 /path/to/azarga/plugins/game-studio/scripts/install_codex.py
```
This puts the skills in `~/.agents/skills/gs-*` and the agents in `~/.codex/agents/gs-*.toml`. Optionally, map the cheap and mid model tiers first with `gs config codex_models '{"haiku":"<model>","sonnet":"<model>"}'`. The first time you open a game repo in Codex, trust it so its `.codex/hooks.json` session brief can run.

Optional, for both tools:
```
python3 /path/to/azarga/plugins/game-studio/scripts/gstate.py config bundle_prefix com.yourname
python3 /path/to/azarga/plugins/game-studio/scripts/gstate.py config toolkit_src /path/to/azarga
```
After changing this repo, run `/plugin marketplace update game-producer` in Claude Code and re-run `install_codex.py`.

## Switching between Claude Code and Codex
- Each game repo has `AGENTS.md`, which Codex reads. Its `CLAUDE.md` only contains `@AGENTS.md`, so both tools follow the same instructions.
- Before stopping, agents write a handoff note with `.game/gs resume T<n> "<done; next step; files>"` and commit. The other tool sees this as a RESUME line in its session brief and continues from it. Bigger tasks also get a plan file in `docs/plans/T<n>.md`.
- Commands have the same names in both tools: `/game-studio:next` in Claude Code is `$gs-next` in Codex, and so on.

## Use
| command | what it does |
|---|---|
| `/game-studio:new-game "Name" [dir]` | Creates a new game repo with a Godot skeleton, state, CLAUDE.md and export presets. |
| `/game-studio:next [T<id> \| auto N \| goal]` | Acts as producer: picks the next task, hands it to the right agent and updates state. |
| `/game-studio:status [all]` | Shows a short summary of this project, or of every project. |
| `/game-studio:ship <platform…\|all>` | Runs preflight, builds, signs, notarizes and uploads. The final submit and release stay with you. |
| `/game-studio:forge-tool <idea>` | Builds a new tool, either for one game or for the shared toolkit. |

**Parallel projects:** open one Claude Code session per game repo. State is stored in each repo (`.game/`), so projects never mix. A registry in `~/.game-studio/registry.json` powers `status all`.

## How it works
- **Phases:** concept → design → prototype → production → polish → release-prep → publishing → live. Starting a phase adds its standard tasks automatically. Each phase has exit criteria, and you confirm every phase change.
- **State CLI** (`.game/gs` in every game repo): handles tasks, bugs with severity, decisions, blockers, release info, version and build numbers. Every change is written to disk, so progress survives across sessions and compaction.
- **Agents:**

  | agent | model | role |
  |---|---|---|
  | `gs-designer` | sonnet | game design |
  | `gs-developer` | sonnet | programming |
  | `gs-release` | sonnet | builds and store uploads |
  | `gs-toolsmith` | sonnet | builds new tools |
  | `gs-qa` | haiku | testing and bug reports |
  | `gs-artist` | haiku | art and audio |
  | `gs-marketer` | haiku | research and store listings |

  The main session acts as producer.
- **Skills** are loaded only when needed: game-design, godot-dev, build-export, publish-steam, publish-apple, store-listing, qa-playtest, art-audio.
- **Scripts** (`gs run <name>`): check, build, preflight, notarize_mac, apple_upload, steam_upload, make_icons, capture, section.
- **Quality gate:** `check` records its result in the state. Phases from prototype onward can't advance until the last check passed. Agents must quote the success line (`CHECK OK`, `BUILD OK`, `UPLOAD OK`) when they close a task.
- **Shared learnings:** `gs learn "…"` saves a lesson to `~/.game-studio/learnings.md`, and `gs learnings <term>` searches it, so lessons from one game help the next.
- **Human gates:** spending money, account and legal steps, pricing, review submission and going live always wait for your approval.

## How it keeps token use low
- A SessionStart hook adds a summary of about 10 lines, so Claude does not need to explore the repo to find out where things stand.
- The commands use `disable-model-invocation`, so their descriptions are not loaded into every session.
- Simple, repeatable work goes to haiku agents. Agents get file paths instead of file contents, and they reply in 8 lines or fewer.
- Scripts filter build and test logs down to an OK/FAIL line plus the error lines.
- Finished tasks are moved to `.game/archive.jsonl` when a phase ends, so `state.json` stays small.

## Default engine
Godot 4: free, uses text scenes (cheap for agents to read and edit), and exports from the command line to Windows, Linux, macOS and iOS. You can use another engine with `--engine <name>`, then add build scripts for it with `/game-studio:forge-tool`.

## Developing this toolkit
See [CONTRIBUTING.md](CONTRIBUTING.md). It covers setting up a checkout, running the checks and sending a change.
