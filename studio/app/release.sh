#!/bin/bash
# Releases the version in plugins/game-studio/.claude-plugin/plugin.json from your Mac. Usage: studio/app/release.sh NOTES.md [--install]
# NOTES.md holds only what is new, for the people who use azarga; the script adds the rest of the text. Run it on main after the merge.
# The release is made only after every check passed for exactly the commit it names. With a "Developer ID Application" certificate in the keychain and
# STUDIO_NOTARY_PROFILE set, it carries the signed and notarized app, and installed copies find it there. --install then builds and installs the app.
set -euo pipefail
NOTES="${1:-}"; case "$NOTES" in ""|/*) ;; *) NOTES="$PWD/$NOTES" ;; esac
cd "$(dirname "$0")"
REPO="$(cd ../.. && pwd)"; fail() { echo "FAIL: $*"; exit 1; }
[ -s "$NOTES" ] || fail "usage: release.sh NOTES.md [--install]; NOTES.md says what is new"
V="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$REPO/plugins/game-studio/.claude-plugin/plugin.json")"
git -C "$REPO" fetch -q --tags origin main || fail "cannot reach origin"
C="$(git rev-parse HEAD)"
[ "$C" = "$(git rev-parse origin/main)" ] || fail "HEAD is not origin/main; a release is a commit of main"
[ -z "$(git -C "$REPO" status --porcelain --untracked-files=no)" ] || fail "commit your changes first; a release has to be what was checked"
NEW="$(git -C "$REPO" ls-files --others --exclude-standard -- studio/app/Sources studio/app/Tests plugins studio/vscode-mcp)"
[ -z "$NEW" ] || fail "these files are not in the commit, but the checks would use them: $NEW"
[ -z "$(git tag -l "v$V")" ] || fail "v$V is released already; raise the version in plugin.json first"
gh auth status > /dev/null 2>&1 || fail "gh is not signed in (gh auth login)"

OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
./check.sh private "$NOTES"
./check.sh pinned --if-new > "$OUT/pinned" 2>&1 & A=$!
./check.sh toolkit --if-new > "$OUT/toolkit" 2>&1 & B=$!
OK=1; wait $A || OK=0; wait $B || OK=0
cat "$OUT/pinned" "$OUT/toolkit"
[ $OK = 1 ] || fail "v$V is not released"

# The app is packaged before the release is made: when Apple refuses it, nothing has been published yet.
FILES=()
if [ -n "${STUDIO_NOTARY_PROFILE:-}" ]; then
  ./build_app.sh --package > "$OUT/package" 2>&1 || { tail -15 "$OUT/package"; fail "v$V is not released: the app could not be packaged"; }
  [ -s dist/update.json ] || { tail -15 "$OUT/package"; fail "v$V is not released: the app is not signed with a Developer ID and notarized"; }
  FILES=("dist/Azarga-$V.dmg" "dist/Azarga-$V.zip" "dist/Azarga-$V.cdx.json" dist/SHA256SUMS dist/azarga.rb dist/update.json)
  KIND="The Azarga Mac app with its \`studio\` CLI, signed and notarized: open \`Azarga-$V.dmg\` and drag it to Applications. The source has the game-studio toolkit for Claude Code and OpenAI Codex, too."
  UPDATE="Azarga shows the new version on Home; one click installs it. From source: pull, then \`studio/app/build_app.sh --install\`."
else
  KIND="A public source release of azarga: the Azarga Mac app and \`studio\` CLI, plus the game-studio toolkit for Claude Code and OpenAI Codex. It is source only: no signed or notarized app is published. Try it without an account, then build the app: [README](https://github.com/0123azhar/azarga/blob/v$V/README.md#see-it-in-a-minute-without-an-account)."
  UPDATE="pull and rebuild from source with \`studio/app/build_app.sh --install\`."
fi

SW="$(python3 -c 'import json; print([p for p in json.load(open("Package.resolved"))["pins"] if p["identity"]=="swilchain-public"][0]["state"]["version"])')"
AT="https://github.com/0123azhar/azarga/blob/v$V"
{
  echo "$KIND"
  echo; echo "**Requirements:** Xcode 26 or later to build it, macOS 14 or later to run it, and Python 3.11 or later for the toolkit check. Built on [SwilChain $SW](https://github.com/0123azhar/swilchain-public/releases/tag/$SW)."
  echo; cat "$NOTES"
  echo; echo "**Checks**, on the maintainer's Mac ($(sw_vers -productName) $(sw_vers -productVersion), $(xcodebuild -version 2> /dev/null | head -1 || echo "Command Line Tools")): $(grep -o '[0-9]* tests passed' "$OUT/pinned" | head -1) against the pinned SwilChain; \`check.sh toolkit\`."
  echo; echo "**Updating:** $UPDATE"
  echo; echo "**Licence:** MIT ([LICENSE.txt]($AT/LICENSE.txt)). The azarga name and icon are covered by [TRADEMARKS.md]($AT/TRADEMARKS.md)."
  echo; echo "**Security:** report vulnerabilities privately through this repository's Security tab ([SECURITY.md]($AT/SECURITY.md)). The maintainer aims to acknowledge reports within 7 days."
} > "$OUT/notes.md"
gh release create "v$V" ${FILES[@]+"${FILES[@]}"} --target "$C" --title "azarga $V$([ ${#FILES[@]} -gt 0 ] || echo ": source preview")" --notes-file "$OUT/notes.md" > /dev/null || fail "GitHub did not make the release v$V"
echo "OK: released v$V (${C:0:7})"

[ "${2:-}" = --install ] || exit 0
# A scheduler or an MCP server of the installed app would lose its program in the middle of its work.
if pgrep -f "(Azarga|Game Studio).app/Contents/MacOS/studio (run|mcp)" > /dev/null; then fail "not installed: the studio is working (studio watch says when it has ended); then run studio/app/build_app.sh --install"; fi
./build_app.sh --install
