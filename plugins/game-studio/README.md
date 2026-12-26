# game-studio: the toolkit for Claude Code and Codex

A Claude Code plugin marketplace with one plugin, **game-studio**. It takes a game from idea to release (Steam, macOS, iOS, iPadOS) using specialist agents. It keeps each project's progress separately, and it is built to use few tokens.

The game code lives in its own repository. This repo holds the agents, skills, scripts and templates, plus the **Studio** Mac app and command line that build apps and games on their own (see the [front page](../../README.md)).

It works in both **Claude Code** and **OpenAI Codex**. All progress is stored in files, so when one tool runs out of quota you can open the same game folder in the other tool and carry on.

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

## Use
| command | what it does |
|---|---|
| `/game-studio:new-game "Name" [dir]` | Creates a new game repo with a Godot skeleton, state, CLAUDE.md and export presets. |
| `/game-studio:next [T<id> \| auto N \| goal]` | Acts as producer: picks the next task, hands it to the right agent and updates state. |
| `/game-studio:status [all]` | Shows a short summary of this project, or of every project. |
| `/game-studio:ship <platform…\|all>` | Runs preflight, builds, signs, notarizes and uploads. The final submit and release stay with you. |
| `/game-studio:forge-tool <idea>` | Builds a new tool, either for one game or for the shared toolkit. |

**Parallel projects:** open one Claude Code session per game repo. State is stored in each repo (`.game/`), so projects never mix. A registry in `~/.game-studio/registry.json` powers `status all`.

## Switching between Claude Code and Codex
- Each game repo has `AGENTS.md`, which Codex reads. Its `CLAUDE.md` only contains `@AGENTS.md`, so both tools follow the same instructions.
- Before stopping, agents write a handoff note with `.game/gs resume T<n> "<done; next step; files>"` and commit. The other tool sees this as a RESUME line in its session brief and continues from it. Bigger tasks also get a plan file in `docs/plans/T<n>.md`.
- Commands have the same names in both tools: `/game-studio:next` in Claude Code is `$gs-next` in Codex, and so on.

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
See [CONTRIBUTING.md](../../CONTRIBUTING.md). It covers setting up a checkout, running the checks and sending a change.
