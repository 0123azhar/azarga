---
name: godot-dev
description: Godot 4 conventions, project layout, headless CLI commands, testing and platform-SDK integration (GodotSteam, Game Center) for game-studio projects.
---
# Godot 4 development

## Binary & CLI (via `.game/gs run …` where possible)
- Binary: `$GODOT`, `godot` on PATH, or `/Applications/Godot.app/Contents/MacOS/Godot` (install: `brew install --cask godot`).
- Import assets: `godot --headless --path . --import` · smoke + tests: `.game/gs run check` · export: `.game/gs run build "<preset>"`.
- Run a scene headless: `godot --headless --path . --quit-after 120 res://scenes/x.tscn`.
- Run an ad-hoc script: `godot --headless --path . -s res://tools/x.gd` (script `extends SceneTree`, call `quit()`).

## Layout & conventions
- `scenes/<feature>/x.tscn` + `scripts/<feature>/x.gd`; autoloads in `scripts/autoload/` (Game, Save, Audio, Settings, Platform).
- Static typing everywhere (`var hp: int`, `-> void`), `class_name` for reusable types, `@export` for tunables, data in `data/*.tres|json`.
- Signals up, calls down. No `get_node("../../x")` chains — use `%UniqueName` or exported NodePaths.
- Input: InputMap actions only (define in project.godot `[input]`); add joypad + touch (TouchScreenButton/Control) for each action.
- UI: Control nodes with anchors/containers; test at 1280x720, 1280x800 (Deck), 2732x2048 (iPad), 2868x1320 (iPhone landscape). Respect `DisplayServer.get_display_safe_area()` on iOS.
- Save: `user://` with versioned JSON; Steam Cloud syncs `user://` when configured in Steamworks Auto-Cloud.
- Performance: object pooling for spawns, avoid per-frame allocations, `mobile` renderer for iOS, profile with `--print-fps`.
- Keep `.tscn` hand-editable: small scenes, instance sub-scenes instead of giant trees.

## Tests
Use GUT: copy `addons/gut` (from github.com/bitwes/Gut release matching Godot version), tests in `tests/test_*.gd` (`extends GutTest`). `gs run check` runs them automatically.

## Platform services (wrap behind a `Platform` autoload so game code never calls SDKs directly)
- Steam: GodotSteam GDExtension (godotsteam.com) in `addons/godotsteam`. `Steam.steamInitEx()` on boot only when `OS.has_feature("steam")` (preset custom feature). Achievements: `Steam.setAchievement(id)` + `Steam.storeStats()`. `steam_appid.txt` for local dev only (gitignored, excluded from export).
- Game Center (iOS/macOS App Store): godot-ios-plugins / GodotApplePlugins GameCenter; gate behind `OS.has_feature("appstore")`.
- Feature tags used by presets: `steam`, `appstore` (see export_presets.cfg custom_features).

## Do not
Read or edit `.godot/`, `*.import`, `build/`; commit `export_credentials` or keys; add C#/.NET (blocks iOS/web exports in some versions) unless the user decides so.
