#!/bin/bash
# Local checks, the same from Terminal and VS Code. Usage: studio/app/check.sh local [SWILCHAIN_DIR] | pinned | toolkit  (local: SwilChain checkout (default ../swilchain or ../swilchain-public beside the repo) + Studio against it; pinned: Studio against Package.resolved; toolkit: plugin scripts, tests and installers)
set -euo pipefail
cd "$(dirname "$0")"
REPO="$(cd ../.. && pwd)"
MODE="${1:-}"
LOG="${TMPDIR:-/tmp}/gs-check-$MODE.log"; : > "$LOG"   # one log per mode, overwritten each run
HOME_DIR="$(mktemp -d)"; trap 'rm -rf "$HOME_DIR"' EXIT
fail() { [ -s "$LOG" ] && { grep -E "error:|failed|Fatal|FAIL" "$LOG" | tail -15 || true; }; echo "FAIL: $1 (log: $LOG)"; exit 1; }
tests() { grep -E "Executed [0-9]+ tests" "$LOG" | tail -1 | sed 's/^[[:space:]]*//'; }
pin() { python3 -c 'import json,sys; p=[p for p in json.load(open("Package.resolved"))["pins"] if p["identity"]=="swilchain-public"][0]["state"]; print(p.get("version"), p["revision"][:7])'; }
resolved_unchanged() {
  # Package.resolved is tracked: no run may rewrite it. A changed copy is put back and the run fails.
  if ! cmp -s Package.resolved "$HOME_DIR/Package.resolved"; then cp "$HOME_DIR/Package.resolved" Package.resolved; fail "$1 changed Package.resolved (restored)"; fi
}
resolved_current() {
  # Package.resolved records the SHA-256 of Package.swift. After an edit of the manifest a run with SWILCHAIN_PATH deletes the file, and
  # neither `swift package resolve` nor `update` renews the hash while the pin still fits.
  [ "$(shasum -a 256 Package.swift | cut -d' ' -f1)" = "$(python3 -c 'import json; print(json.load(open("Package.resolved")).get("originHash"))')" ] \
    || fail "Package.resolved was not renewed after an edit of Package.swift; run (cd studio/app && rm Package.resolved && swift package resolve) and commit both"
}
cp Package.resolved "$HOME_DIR/Package.resolved"
export STUDIO_STRICT=1                           # a warning in Studio's own code fails the check (Package.swift)

case "$MODE" in
  local)
    resolved_current
    SW="${2:-${SWILCHAIN_PATH:-}}"
    if [ -z "$SW" ]; then   # the sibling checkout, ../swilchain or ../swilchain-public (Package.swift takes the package name from the folder)
      for d in "$REPO/../swilchain" "$REPO/../swilchain-public"; do
        [ -f "$d/Package.swift" ] || continue
        [ -z "$SW" ] || fail "both ../swilchain and ../swilchain-public exist; pick one: check.sh local <dir>"
        SW="$d"
      done
    fi
    [ -n "$SW" ] && [ -f "$SW/Package.swift" ] || fail "no SwilChain checkout at ${SW:-../swilchain or ../swilchain-public} (clone github.com/0123azhar/swilchain-public beside the repo)"
    SW="$(cd "$SW" && pwd)"
    (cd "$SW" && swift test) > "$LOG" 2>&1 || fail "SwilChain tests in $SW"
    echo "$(basename "$SW") ($(git -C "$SW" rev-parse --short HEAD)$([ -n "$(git -C "$SW" status --porcelain)" ] && echo ' + uncommitted changes')): $(tests)"
    SWILCHAIN_PATH="$SW" GAME_STUDIO_HOME="$HOME_DIR/gshome" swift test > "$LOG" 2>&1 || { resolved_unchanged "local test"; fail "Studio tests against $SW"; }
    resolved_unchanged "local test"
    echo "studio against local swilchain: $(tests)"
    echo "OK: both packages pass with SWILCHAIN_PATH=$SW; Package.resolved unchanged (still pins $(pin))" ;;
  pinned)
    resolved_current
    unset SWILCHAIN_PATH
    swift package resolve --disable-automatic-resolution > "$LOG" 2>&1 || fail "cannot get the pinned SwilChain (needs GitHub access, or the SwiftPM cache from an earlier online build)"
    GAME_STUDIO_HOME="$HOME_DIR/gshome" swift test --disable-automatic-resolution > "$LOG" 2>&1 || { resolved_unchanged "pinned test"; fail "Studio tests against the pinned SwilChain"; }
    resolved_unchanged "pinned test"
    echo "studio against swilchain $(pin): $(tests)"
    echo "OK: Studio passes against the pinned release; Package.resolved unchanged" ;;
  toolkit)
    cd "$REPO"
    # Every step's status counts (a `{ ...; } || fail` group would ignore all but the last), and every
    # scaffold, installer and test runs in a disposable home, never the operator's ~/.game-studio or ~/.codex.
    export PYENV_ROOT="${PYENV_ROOT:-$HOME/.pyenv}"   # keep pyenv shims working after HOME moves
    export HOME="$HOME_DIR/home" GAME_STUDIO_HOME="$HOME_DIR/gshome" CODEX_HOME="$HOME_DIR/codex"
    mkdir -p "$HOME"
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null || fail "toolkit: needs Python 3.11 or later; python3 is $(python3 --version 2>&1)"
    step() { "$@" >> "$LOG" 2>&1 || fail "toolkit step: $*"; }
    while IFS= read -r -d '' script; do step bash -n "$script"; done < <(find plugins/game-studio -type f -name '*.sh' -print0)
    step bash -n studio/app/build_app.sh studio/app/check.sh studio/app/restore_app.sh studio/app/embed_model.sh studio/app/capture_live.sh
    step python3 -m unittest discover -s plugins/game-studio/tests
    step python3 plugins/game-studio/scripts/new_project.py "$HOME_DIR/demo" --name Demo
    (cd "$HOME_DIR/demo" && step .game/gs brief && step .game/gs tools) || exit 1
    step python3 plugins/game-studio/scripts/install_codex.py --agents-home "$HOME_DIR/agents" --codex-home "$CODEX_HOME"
    step python3 -c 'import glob,os,tomllib; paths=glob.glob(os.environ["CODEX_HOME"]+"/agents/*.toml"); assert paths; [tomllib.load(open(p,"rb")) for p in paths]; print(len(paths), "agent TOMLs parse")'
    [ -s "$GAME_STUDIO_HOME/codex-manifest.json" ] || fail "toolkit: the Codex install wrote no manifest in the disposable home"
    echo "unittest: $(grep -E '^Ran [0-9]+ tests' "$LOG" | tail -1); $(tail -1 "$LOG")"
    echo "OK: toolkit scripts, tests, scaffolding and Codex install pass" ;;
  *) echo "FAIL: usage: check.sh local [SWILCHAIN_DIR] | pinned | toolkit"; exit 1 ;;
esac
