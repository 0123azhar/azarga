---
name: new-game
description: Scaffold a new game project repo with game-studio state, templates and an engine skeleton.
argument-hint: "<name>" [dir] [--platforms steam-win,steam-mac,steam-linux,ios,ipados,macos-appstore,macos-direct]
disable-model-invocation: true
---
Create a new game project. Arguments: $ARGUMENTS

1. Need: name, target dir, platforms, one-line concept. Take them from the arguments; ask the user (one question round) only for what is missing. Defaults: dir = sibling of the current repo named <slug>; platforms = steam-win,steam-mac,ios,ipados; engine = godot (see "Engine").
2. Toolkit dir: `TK="$(cat ~/.game-studio/toolkit)"` (written by the Claude Code hook or the Codex installer). Run:
   `python3 "$TK/scripts/new_project.py" <dir> --name "<name>" --platforms <list> [--bundle <id>]`
   Bundle prefix defaults to `gs config bundle_prefix`; offer to set it once: `python3 "$TK/scripts/gstate.py" config bundle_prefix com.yourname`.
3. In the new dir: `.game/gs decide "concept: <one line>"`, `git add -A && git commit -m "Scaffold <name>"`.
4. Offer to create a GitHub repo for it. Do not push without a yes.
5. Tell the user in ≤5 lines: path, platforms, and "open Claude Code (`/game-studio:next`) or Codex (`$gs-next`) in that folder". State, hooks and AGENTS.md are per-repo: one session per game; run several side by side for parallel projects, and switch tools freely.

Engine: Godot 4 is the default — free, text-based scenes (cheap for agents), headless CLI export to Windows/Linux/macOS/iOS. If the user insists on another engine, scaffold with `--engine <name>` (generic templates only), record it with `gs decide`, and suggest the forge-tool skill for engine-specific build scripts.
