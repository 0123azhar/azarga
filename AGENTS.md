# azarga (developed as game-producer)

Two products, one repo; the apps and games they make live in their own repos. Everything must work identically from **Claude Code and OpenAI Codex** (the user switches when a quota runs out). CLAUDE.md just imports this file.

- **Studio** (`studio/`): autonomous product studio for Apple-platform apps and games. Swift engine, `studio` CLI and Mac app in `studio/app` (SwiftPM; the only dependency is the first-party SwilChain package). Manual: `studio/README.md`; it and `docs/studio/*.md` ship inside the app and are indexed by its Guide, so keep them current when behaviour changes.
- **game-studio plugin** (`plugins/game-studio/{agents,skills,hooks,scripts,templates}`, marketplace `.claude-plugin/marketplace.json`): interactive skills, agents and the `gs` state CLI; the studio reuses its scripts and templates (`templates/swift/`, `templates/godot/`). Codex gets generated copies via `scripts/install_codex.py` (skills → `~/.agents/skills/gs-*`, agents → `~/.codex/agents/gs-*.toml`); sources stay in Claude format, never hand-edit the copies.

## Rules for every change
- **Best result first, then the fewest tokens:** token cost is the main design constraint, never a reason to skip needed quality. Always-loaded skill descriptions stay one line; user-only commands use `disable-model-invocation: true` (→ `allow_implicit_invocation: false` in Codex); CLI and script output is one sentinel OK/FAIL line + ≤20 lines.
- **Disk hygiene:** anything that persists generated data (logs, caches, artifacts, backups, worktrees) needs bounded size or explicit retention/cleanup. Automatic cleanup never deletes user repos or source files.
- Bump `version` in `plugins/game-studio/.claude-plugin/plugin.json` on every change (it is also the release tag version). Never commit secrets, signing keys or store credentials.

## Studio (`studio/app`)
- Test: `studio/app/check.sh pinned` (Studio against the pinned SwilChain; Sim provider, tests never call real providers or touch `~/.game-studio`), `studio/app/check.sh local` when SwilChain changes too, `studio/app/check.sh toolkit` for the plugin. Install: `./build_app.sh --install` (runs the tests first). Everything runs on this Mac: GitHub only hosts the Git repository. There are no GitHub Actions workflows and none may be added (owner's decision, 2026-12-22), nor paid services.
- SwilChain framework: the repo github.com/0123azhar/swilchain-public (sibling checkout `../swilchain` or `../swilchain-public`; `Package.swift` takes the package name from the folder), pinned by an exact version in `studio/app/Package.swift` and the tracked `Package.resolved`; `SWILCHAIN_PATH` overrides it for local development and must never change `Package.resolved`. Framework changes go there, get a tag, then a pin bump here. Framework internals Studio uses are `@_spi(Internal) public` (import with `@_spi(Internal) import`), never plain `public`. History: `studio/FRAMEWORK.md`.
- Sources are grouped by feature (studio/README.md, "Modules") and tests use the same folders. `SourceRulesTests` fails on a file over 1,000 lines, a file outside a folder, stored state that is changed without a transaction, and a view with an endless animation. `check.sh` also fails on compiler warnings.
- New CLI commands go in the single array in `CLI.swift`, which is at the Swift type-checker's time limit: write `{ a, o in try helper(a, &o) }` with a static helper, never a multi-statement closure. Every command and owner tool must be listed in `Guide.catalogue` (`GuideTests` enforces it).
- `DB.swift` schema changes must keep existing `studio.db` files working (add columns, never rename/drop).
- Agent and owner tool arguments are bounded at dispatch (`MCPServer.bounded`): every integer param declares the range its tool can use (`i(name, range)`; `MCPServer.anyInt` only for ids and stored values), and `BoundsTests` enforces it.

## Plugin (`plugins/game-studio`)
- **Dual runtime:** logic lives in scripts (`gs …`) and plain files. Skills/agents may use Claude-only frontmatter (the installer strips it), but bodies must not rely on Claude-only tools/variables (`${CLAUDE_PLUGIN_ROOT}`, named tools) without a neutral fallback; find the toolkit via `~/.game-studio/toolkit`. Game repos get `AGENTS.md` (+ `CLAUDE.md` = `@AGENTS.md`); session briefs come from the plugin hook (Claude) and `.codex/hooks.json` (Codex).
- Scripts: bash or python3 stdlib only; line 2 = one-line description with usage (shown by `gs tools`); shell scripts source `_lib.sh`.
- `scripts/gstate.py` stays backward compatible with existing `.game/state.json` (`.get` with defaults); state writes stay flock-serialised. Phase task seeds (`PHASE_TASKS`) and exit criteria (`skills/next/SKILL.md`) stay in sync.
- Test with `GAME_STUDIO_HOME=$TMPDIR/gshome`: `python3 plugins/game-studio/scripts/new_project.py $TMPDIR/demo --name Demo` and exercise `.game/gs` there; `install_codex.py --agents-home $TMPDIR/a --codex-home $TMPDIR/c` and parse the TOMLs; `bash -n` every shell script; `python3 -m unittest discover -s plugins/game-studio/tests`. Refresh after changes: Claude `/plugin marketplace update game-producer`; Codex re-run `install_codex.py`.

## Inspiration (check before designing agents, skills, workflows or state handling)
Look at how established agentic-dev projects solve it and borrow good patterns (adapt, don't copy wholesale; respect licenses), weighed against token cost.
- https://github.com/garrytan/gstack — role skills as a sprint; sentinel-verified steps; host-specific generated skills; `/learn`. *Borrowed:* sentinel lines + quality gate, `gs learn`.
- https://github.com/open-gsd/gsd-core — thin orchestrator + fresh-context executors, `.planning/STATE.md`, `continue-here`, one installer for many runtimes, lockfile. *Borrowed:* `gs resume` handoff, plan files, install_codex transform, flock.
- https://github.com/bmad-code-org/BMAD-METHOD — phased role agents, doc sharding, one build per story; game-dev module (bmad-module-game-dev-studio). *Borrowed:* section-level doc reading (`gs run section`).
- https://github.com/obra/superpowers — brainstorm→plan→execute, TDD, subagent-per-task with review, verification-before-completion; one skills tree for Claude + Codex. *Borrowed:* plan files with exact steps, test-first rule, explicit cheap model/effort per subagent.
- and similar well-regarded Claude Code / Codex agent-workflow repos.
