#!/bin/bash
# Puts the SwilChain that Package.resolved names into the build folder, and proves it. check.sh and build_app.sh run this before they build.
# SwiftPM trusts its own note of what is there. An editor's code index that ran in the seconds of a branch switch had checked out another
# version beside that note: `swift package resolve` saw nothing to do, and the check built against a version that it did not name.
set -euo pipefail
cd "$(dirname "$0")"
DIR="${STUDIO_BUILD:-.build}"; AT="$DIR/checkouts/swilchain-public"      # STUDIO_BUILD: another build folder, as in check.sh
WANT="$(python3 -c 'import json; print([p for p in json.load(open("Package.resolved"))["pins"] if p["identity"]=="swilchain-public"][0]["state"]["revision"])')"
have() { [ -d "$AT/.git" ] || { echo nothing; return; }; echo "$(git -C "$AT" rev-parse HEAD)$([ -z "$(git -C "$AT" status --porcelain)" ] || echo ' with changes')"; }
swift package --scratch-path "$DIR" resolve --disable-automatic-resolution
if [ "$(have)" != "$WANT" ]; then
  echo "note: the build folder held SwilChain $(have); getting the pinned one again"
  rm -rf "$AT" "$DIR/workspace-state.json"
  swift package --scratch-path "$DIR" resolve --disable-automatic-resolution
fi
[ "$(have)" = "$WANT" ] || { echo "FAIL: the build folder holds SwilChain $(have), not the pinned $WANT"; exit 1; }
