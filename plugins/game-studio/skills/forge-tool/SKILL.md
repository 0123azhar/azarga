---
name: forge-tool
description: Create a reusable development tool (script, generator, pipeline step, editor plugin, or new skill) for this game or for all game-studio projects.
argument-hint: "<what the tool should do>"
disable-model-invocation: true
---
Tool request: $ARGUMENTS

1. Check it doesn't exist: `.game/gs tools` (outside a project: `python3 "$(cat ~/.game-studio/toolkit)/scripts/gstate.py" tools`) and `gs learnings <keyword>`.
2. If the tool sounds reusable and `gs config toolkit_src` is empty, ask the user for the toolkit source repo path once and save it: `gs config toolkit_src <path>`.
3. Delegate to the **gs-toolsmith** agent (or follow its instructions inline) with the request, recommended scope (project vs toolkit) and the toolkit_src path.
4. Relay its ≤8-line result. If it changed the toolkit, remind the user to refresh both runtimes: Claude Code `/plugin marketplace update game-producer`; Codex `python3 <toolkit_src>/plugins/game-studio/scripts/install_codex.py`.

Good candidates: anything an agent did twice by hand, any step with long raw output (wrap + filter), asset pipelines (atlas packing, audio normalisation), level/data validators, localisation extract/merge, screenshot framing, changelog generation.
