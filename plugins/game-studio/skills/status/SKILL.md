---
name: status
description: Show the current game project's status, or the portfolio of all game-studio projects.
argument-hint: "[all]"
disable-model-invocation: true
---
- Argument `all`, or not inside a game project: `python3 "$(cat ~/.game-studio/toolkit)/scripts/gstate.py" portfolio`
- Otherwise: `.game/gs brief --full`.

Show the output as-is in a code block, then at most one line recommending the next action. No other commentary.
