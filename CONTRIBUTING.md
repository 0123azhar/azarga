# Contributing to azarga

Thank you for helping. This page covers setting up a checkout, running the checks and sending a change.

## What you need

- A Mac with Xcode 26 or later. The Command Line Tools alone build only the `studio` command: they lack the SwiftUI macros of the window and the XCTest of the tests. The finished app runs on macOS 14 or later
- Python 3.11 or later for the toolkit check (`python3 --version`)
- Git

You do not need Claude Code, Codex or any account to build and test. The test suites use the simulated `Sim` provider. They make no provider calls and never read your real `~/.game-studio`.

## Set up

Clone this repository and, next to it, the [SwilChain](https://github.com/0123azhar/swilchain-public) framework:

```sh
git clone https://github.com/0123azhar/azarga.git
git clone https://github.com/0123azhar/swilchain-public.git   # optional: only needed to change the framework
cd azarga
```

Keep the checkout outside `/tmp` and `/private/var/folders`. The agent terminal sandbox always allows writes to those folders, so the sandbox tests fail when the checkout is inside them.

Studio resolves the exact SwilChain release pinned in `studio/app/Package.resolved`. You need the sibling checkout only when you change SwilChain too. Open `game-producer.code-workspace` in VS Code to work on both together.

## Run the checks

Run these from the repository root.

```sh
studio/app/check.sh pinned    # Studio's Swift tests against the pinned SwilChain release
studio/app/check.sh toolkit   # plugin scripts, Python tests, scaffolding and the Codex install, in a disposable home
studio/app/check.sh simulator # the hands-on driver on a trial iPhone and iPad; after a change of a driver
studio/app/check.sh private   # before you publish: no home folders, and none of the words in ~/.game-studio/private-names
studio/app/check.sh local     # SwilChain's tests, then Studio against ../swilchain-public (when you change both)
```

`pinned` and `local` also fail on a compiler warning in Studio's own code. Each check prints a single `OK:` or `FAIL:` line. `--if-new` after the mode skips a check that has already passed on exactly these files. On failure the full log is in `$TMPDIR/gs-check-<mode>.log` (in a worktree with its name at the end). In VS Code the same checks are tasks (**Terminal > Run Task**), and the **Testing** view runs single tests. `studio demo` shows a change at work without an account; to try it in the app, see [Then with your own app](README.md#then-with-your-own-app).

Working with an AI agent? [AGENTS.md](AGENTS.md) names the commands that spare it from reading the whole source.

## Making a change

- Keep a pull request to one change, and add or update a test that fails without it. Tests stay hermetic: they use a temporary `GAME_STUDIO_HOME` and the `Sim` provider.
- Bump `version` in `plugins/game-studio/.claude-plugin/plugin.json` in every pull request.
- Skills, agents and scripts must work in both Claude Code and Codex. Logic belongs in the `gs` scripts and plain files. `scripts/install_codex.py` generates the Codex copies, so never edit those copies by hand.
- When behaviour changes, update `studio/README.md` and `docs/studio/*.md`. The app's Guide indexes them.
- Keep existing `studio.db` files and `.game/state.json` files working. Add columns or keys, and never rename or drop them.
- Never commit secrets, signing material, provider tokens or anything from your own `~/.game-studio`.

## Sending a pull request

Fork the repository, push a branch and open a pull request against `main`. Include the output lines of the checks you ran. GitHub runs the same checks for the pull request, and a maintainer runs them on a Mac before a release. The maintainer develops in a private upstream and may land your change through it. Your authorship is kept, either as the commit author or as a `Co-authored-by` line.

By contributing, you agree that your contribution is licensed under the MIT License that covers this repository.

## Reporting security problems

Do not open a public issue. Follow [SECURITY.md](SECURITY.md).
