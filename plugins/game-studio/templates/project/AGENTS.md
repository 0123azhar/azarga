# {{NAME}}

Game built with the **game-studio** toolkit. Works the same in Claude Code and Codex — switch tools any time (e.g. when one quota runs out); all progress lives in files.

## State (single source of truth)
- Project state lives in `.game/` and is changed ONLY via `.game/gs` (never hand-edit state.json).
- A brief is injected at session start (if not: run `.game/gs brief`). Don't re-read docs/code to rediscover status; `.game/gs brief --full` for more.
- After each unit of work: `.game/gs task done T<n> "<note quoting the evidence, e.g. CHECK OK>"`. Decisions: `gs decide "..."`. User-needed blockers: `gs block "..."`. New work: `gs task add "title" --owner <role> [--sev P0-P3]`.
- **Handoff:** after every meaningful step of a multi-step task, and always before stopping, run `.game/gs resume T<n> "<done so far; exact next step; files touched>"` and commit. A different tool/session continues from the RESUME line.
- Lessons that would help future games: `.game/gs learn "..."`; check `.game/gs learnings <term>` before solving a tricky problem.

## Commands (skills)
| | Claude Code | Codex |
|---|---|---|
| continue | `/game-studio:next` | `$gs-next` |
| status | `/game-studio:status` | `$gs-status` |
| ship | `/game-studio:ship <platform>` | `$gs-ship <platform>` |
| new tool | `/game-studio:forge-tool <idea>` | `$gs-forge-tool <idea>` |
In Codex every toolkit skill and agent is prefixed `gs-` (skill `godot-dev` → `$gs-godot-dev`; agents are `gs-designer`, `gs-developer`, …).
Scripts: `.game/gs tools` lists them; run with `.game/gs run <name> [args]` (`check`, `build`, `preflight`, `section`, …).

## Token discipline
- Read docs by section: `.game/gs run section docs/gdd.md "Controls"`. Grep/Glob before Read; line ranges, not whole files.
- Never read `.godot/`, `build/`, `*.import`, binaries. Use filtered script output, not raw logs.
- Subagents get a fresh context with task id + file paths (not contents) and reply in ≤8 lines.
- Verification is by sentinel lines (`CHECK OK`, `BUILD OK`, `UPLOAD OK`) — never claim done without one.

## Human gates (always ask the user first)
Money (fees, pricing, ads), accounts/legal/tax/agreements, age-rating & privacy forms, App Review submission, Steam release/default-branch promotion, deleting builds, anything public.

## Layout
`docs/` pitch, gdd, market, playtest, plans/ · `scenes/` `scripts/` `assets/` (licenses in `assets/LICENSES.md`) · `tests/` · `tools/` (project tools, `tools/INDEX.md`) · `store/` listings & media · `build/` (ignored)
