#!/bin/bash
# Local checks, the same from Terminal and VS Code. Usage: studio/app/check.sh local [SWILCHAIN_DIR] | pinned [--if-new] | toolkit [--if-new] | simulator | private [FILE]  (--if-new: not again for files that passed; local: SwilChain checkout (default ../swilchain-public beside the repo, else ../swilchain) + Studio against it; pinned: Studio against Package.resolved; toolkit: plugin scripts, tests and installers; simulator: the hands-on driver, on a trial iPhone and iPad; private: nothing of yours in what you are about to publish)
set -euo pipefail
FILE="${2:-}"; case "$FILE" in ""|/*) ;; *) FILE="$PWD/$FILE" ;; esac      # what the caller names is relative to where the caller is
cd "$(dirname "$0")"
REPO="$(cd ../.. && pwd)"
MODE="${1:-}"
LOG="${TMPDIR:-/tmp}/gs-check-$MODE$([ ! -f "$REPO/.git" ] || echo "-$(basename "$REPO")").log"; : > "$LOG"   # one log per mode and worktree, overwritten each run
HOME_DIR="$(mktemp -d)"; trap 'rm -rf "$HOME_DIR"' EXIT
fail() { [ -s "$LOG" ] && { grep -E "error:|failed|Fatal|FAIL" "$LOG" | tail -15 || true; }; echo "FAIL: $1 (log: $LOG)"; exit 1; }
tests() { grep -E "Executed [0-9]+ tests" "$LOG" | tail -1 | sed 's/^[[:space:]]*//'; }
# Every test of Studio, its classes in several processes side by side (parallel_tests.py). STUDIO_BUILD: a build folder of your own, on a fast disk.
BUILD=(); [ -z "${STUDIO_BUILD:-}" ] || BUILD=(--scratch-path "$STUDIO_BUILD")
suite() {
  swift build --build-tests ${BUILD[@]+"${BUILD[@]}"} "$@" > "$LOG" 2>&1 || return 1
  if xcrun --find xctest > /dev/null 2>&1; then ./parallel_tests.py "$LOG" ${BUILD[@]+"${BUILD[@]}"} > "$HOME_DIR/result" 2>&1 || { cat "$HOME_DIR/result"; return 1; }
  else swift test --skip-build --parallel ${BUILD[@]+"${BUILD[@]}"} "$@" >> "$LOG" 2>&1 || return 1; echo "OK: $(grep -cE '^\[[0-9]+/[0-9]+\] Testing ' "$LOG") tests passed" > "$HOME_DIR/result"; fi
}
passed() { sed -n 's/^OK: //p' "$HOME_DIR/result"; }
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
export STUDIO_STRICT="${STUDIO_STRICT-1}"                           # a warning in Studio's own code fails the check (Package.swift)

# A check that passed is remembered for exactly these files, this macOS and this Xcode, so that release.sh does not run it a second time.
SEEN="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/checks-passed"
state() {
  [ -z "$(git -C "$REPO" status --porcelain --untracked-files=no)" ] && [ -z "$(git -C "$REPO" ls-files --others --exclude-standard -- studio/app/Sources studio/app/Tests plugins studio/vscode-mcp)" ] || return 1
  echo "$MODE $(git -C "$REPO" rev-parse 'HEAD^{tree}') $(sw_vers -buildVersion) $(xcodebuild -version 2> /dev/null | tail -1 | tr -d ' ')"
}
remember() { local now; if now="$(state)" && [ "$now" = "$BEFORE" ] && [ -n "$STUDIO_STRICT" ]; then echo "$now | $1" >> "$SEEN"; fi; }      # nothing changed while it ran
BEFORE="$(state || true)"
if [ "${2:-}" = --if-new ]; then
  LINE="$([ -n "$BEFORE" ] && [ -f "$SEEN" ] && grep -F "$BEFORE | " "$SEEN" | tail -1 || true)"
  if [ -n "$LINE" ]; then echo "${LINE#* | }"; echo "OK: $MODE passed before for exactly these files"; exit 0; fi
fi

case "$MODE" in
  local)
    resolved_current
    SW="${2:-${SWILCHAIN_PATH:-}}"
    if [ -z "$SW" ]; then   # the sibling checkout, named like the pinned repository, or any clone called swilchain (Captures.testCommand picks the same)
      for d in "$REPO/../swilchain-public" "$REPO/../swilchain"; do if [ -f "$d/Package.swift" ]; then SW="$d"; break; fi; done
    fi
    [ -n "$SW" ] && [ -f "$SW/Package.swift" ] || fail "no SwilChain checkout at ${SW:-../swilchain-public or ../swilchain} (clone github.com/0123azhar/swilchain-public beside the repo)"
    SW="$(cd "$SW" && pwd)"
    # The flags of SwilChain's own check, so that neither compiles the other's build again.
    (cd "$SW" && swift test ${STUDIO_STRICT:+-Xswiftc -warnings-as-errors}) > "$LOG" 2>&1 || fail "SwilChain tests in $SW"
    echo "$(basename "$SW") ($(git -C "$SW" rev-parse --short HEAD)$([ -n "$(git -C "$SW" status --porcelain)" ] && echo ' + uncommitted changes')): $(tests)"
    SWILCHAIN_PATH="$SW" GAME_STUDIO_HOME="$HOME_DIR/gshome" suite || { resolved_unchanged "local test"; fail "Studio tests against $SW"; }
    resolved_unchanged "local test"
    echo "studio against local swilchain: $(passed)"
    echo "OK: both packages pass with SWILCHAIN_PATH=$SW; Package.resolved unchanged (still pins $(pin))" ;;
  pinned)
    resolved_current
    unset SWILCHAIN_PATH
    ./resolve.sh > "$LOG" 2>&1 || fail "cannot get the pinned SwilChain (needs GitHub access, or the SwiftPM cache from an earlier online build)"
    GAME_STUDIO_HOME="$HOME_DIR/gshome" suite --disable-automatic-resolution || { resolved_unchanged "pinned test"; fail "Studio tests against the pinned SwilChain"; }
    resolved_unchanged "pinned test"
    echo "studio against swilchain $(pin): $(passed)"
    remember "studio against swilchain $(pin): $(passed)"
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
    while IFS= read -r -d '' script; do step bash -n "$script"; done < <(find plugins/game-studio studio/app -name .build -prune -o -type f -name '*.sh' -print0)
    step python3 -m unittest discover -s plugins/game-studio/tests
    step python3 plugins/game-studio/scripts/new_project.py "$HOME_DIR/demo" --name Demo
    (cd "$HOME_DIR/demo" && step .game/gs brief && step .game/gs tools) || exit 1
    step python3 plugins/game-studio/scripts/install_codex.py --agents-home "$HOME_DIR/agents" --codex-home "$CODEX_HOME"
    step python3 -c 'import glob,os,tomllib; paths=glob.glob(os.environ["CODEX_HOME"]+"/agents/*.toml"); assert paths; [tomllib.load(open(p,"rb")) for p in paths]; print(len(paths), "agent TOMLs parse")'
    [ -s "$GAME_STUDIO_HOME/codex-manifest.json" ] || fail "toolkit: the Codex install wrote no manifest in the disposable home"
    echo "unittest: $(grep -E '^Ran [0-9]+ tests' "$LOG" | tail -1); $(tail -1 "$LOG")"
    remember "unittest: $(grep -E '^Ran [0-9]+ tests' "$LOG" | tail -1)"
    echo "OK: toolkit scripts, tests, scaffolding and Codex install pass" ;;
  simulator)
    # A sample app on simulators of its own, made and deleted by `studio scratch`: every kind of tap, text, scroll and question, about 5 minutes.
    # Not part of the other checks: it needs an iOS runtime, and after a change of SimulatorDriver, UIDrive or the driver app it is the one that tells.
    swift build --product studio > "$LOG" 2>&1 || { resolved_unchanged "build"; fail "studio does not build"; }
    resolved_unchanged "build"
    STUDIO="$(swift build --show-bin-path)/studio"; export GAME_STUDIO_HOME="$HOME_DIR/gshome"
    trap '"$STUDIO" scratch remove check-iphone > /dev/null 2>&1 || true; "$STUDIO" scratch remove check-ipad > /dev/null 2>&1 || true; rm -rf "$HOME_DIR"' EXIT
    drive() {
      "$STUDIO" scratch new --name "check-$1" --simulator "$1" > "$HOME_DIR/$1.log" 2>&1 || return 1
      GAME_STUDIO_HOME="$GAME_STUDIO_HOME/scratch/check-$1" "$STUDIO" call --steps "Tests/Live/driver-$1.json" >> "$HOME_DIR/$1.log" 2>&1
    }
    # One after the other: two simulators that start at once slow each other down, and iOS then goes wrong in ways that say nothing about the driver.
    OK=1; drive iphone || OK=0; drive ipad || OK=0
    cat "$HOME_DIR/iphone.log" "$HOME_DIR/ipad.log" > "$LOG" 2> /dev/null || true
    [ $OK = 1 ] || { grep -A 3 BAD "$LOG" | head -20 || true; fail "the driver on a simulator"; }
    echo "OK: iPhone and iPad: $(grep -c '^ok ' "$LOG") steps as expected" ;;
  private)
    # The repository is public. Looks through FILE and all that differs from the last release, also the commit texts, for home folders and for
    # the words in ~/.game-studio/private-names (one regular expression a line: your name, your devices, apps you have not announced).
    [ -z "$FILE" ] || [ -r "$FILE" ] || fail "cannot read $FILE"
    cd "$REPO"; NAMES="$HOME/.game-studio/private-names"; BASE="$(git describe --tags --abbrev=0 --match 'v*' 2> /dev/null || git rev-list --max-parents=0 HEAD | tail -1)"
    { echo '/Users/[a-z]'; if [ -f "$NAMES" ]; then grep -v '^[[:space:]]*$' "$NAMES" || true; fi; } > "$HOME_DIR/names"
    { git diff "$BASE" | grep '^+' || true; git log "$BASE..HEAD" --format='%B'; git ls-files --others --exclude-standard -- '*.swift' '*.md' '*.json' '*.sh' | while IFS= read -r f; do cat "$f"; done; if [ -n "$FILE" ]; then cat "$FILE"; fi; } > "$LOG"
    FOUND=0; grep -niE -f "$HOME_DIR/names" "$LOG" > "$HOME_DIR/found" 2>&1 || FOUND=$?      # 0: found, 1: nothing, more: a word that is no expression
    if [ "$FOUND" != 1 ]; then sed -n 1,20p "$HOME_DIR/found" | cut -c1-200
      [ "$FOUND" = 0 ] && echo "FAIL: private words since $BASE (above)" || echo "FAIL: grep could not look for the words in $NAMES (above)"; exit 1; fi
    echo "OK: nothing private since $BASE$([ -f "$NAMES" ] || echo " (no $NAMES, so only home folders were looked for)")" ;;
  *) echo "FAIL: usage: check.sh local [SWILCHAIN_DIR] | pinned | toolkit | simulator | private [FILE]; pinned and toolkit take --if-new"; exit 1 ;;
esac
