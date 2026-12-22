#!/bin/bash
# Build "Game Studio.app" (window app + studio CLI inside) into dist/. Usage: studio/app/build_app.sh [--install] [--package]  (--install runs `swift test` first and refuses on failure; SWILCHAIN_PATH=<checkout> builds against a local SwilChain instead of the pinned one; then copies it to ~/Applications; --package makes a universal build and dist/Game Studio.dmg to share with another Mac)
set -euo pipefail
cd "$(dirname "$0")"
INSTALL=0; PACKAGE=0; ARCH=""
for a in "$@"; do case "$a" in --install) INSTALL=1;; --package) PACKAGE=1; ARCH="--arch arm64 --arch x86_64";; *) echo "FAIL: unknown option $a"; exit 1;; esac; done
GS_HOME="${GAME_STUDIO_HOME:-$HOME/.game-studio}"; REPO="$(cd ../.. && pwd)"
SCRATCH="$(mktemp -d)"; trap 'rm -rf "$SCRATCH"' EXIT
# SwilChain comes pinned from Package.resolved (github.com/0123azhar/swilchain-public); the build never rewrites the pin.
# SWILCHAIN_PATH=<checkout> builds against a local checkout instead (see Package.swift); such a build is marked in the app.
SWILCHAIN_PATH="${SWILCHAIN_PATH:-}"; RESOLVE=""
if [ -z "$SWILCHAIN_PATH" ]; then
  RESOLVE="--disable-automatic-resolution"
  swift package resolve $RESOLVE > "$SCRATCH/resolve.log" 2>&1 || { tail -5 "$SCRATCH/resolve.log"
    echo "FAIL: cannot get the pinned SwilChain (needs GitHub access, or the SwiftPM cache from an earlier online build)"; exit 1; }
else
  echo "note: building against the local SwilChain at $SWILCHAIN_PATH, not the pinned release"
fi
# Guard rail: nothing replaces the installed app unless the whole test suite passes. No flag skips this.
# Tests and the smoke run below get a scratch home, so they can never touch the real studio data.
if [ "$INSTALL" = 1 ]; then
  # A local SwilChain checkout has its own tests; they gate the install too.
  if [ -n "$SWILCHAIN_PATH" ]; then
    if ! (cd "$SWILCHAIN_PATH" && swift test > "$SCRATCH/fw.log" 2>&1); then
      grep -E "error:|failed|Fatal" "$SCRATCH/fw.log" | tail -15
      echo "FAIL: SwilChain swift test did not pass; the installed app was left as it is"; exit 1
    fi
    echo "framework tests: $(grep -E "Executed [0-9]+ tests" "$SCRATCH/fw.log" | tail -1 | sed 's/^[[:space:]]*//')"
  fi
  # shellcheck disable=SC2086
  if ! GAME_STUDIO_HOME="$SCRATCH/gshome" swift test $RESOLVE > "$SCRATCH/test.log" 2>&1; then
    grep -E "error:|failed|Fatal" "$SCRATCH/test.log" | tail -15
    echo "FAIL: swift test did not pass; the installed app was left as it is"; exit 1
  fi
  echo "tests: $(grep -E "Executed [0-9]+ tests" "$SCRATCH/test.log" | tail -1 | sed 's/^[[:space:]]*//')"
fi
# shellcheck disable=SC2086
swift build -c release $ARCH $RESOLVE 2>&1 | tail -3
# shellcheck disable=SC2086
BIN="$(swift build -c release $ARCH $RESOLVE --show-bin-path)"
APP="dist/Game Studio.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/StudioApp" "$BIN/studio" "$APP/Contents/MacOS/"
cp AppIcon.icns "$APP/Contents/Resources/"        # drawn by icon.swift
VERSION="$(plutil -extract version raw -o - "$REPO/plugins/game-studio/.claude-plugin/plugin.json")"; BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
# macOS shows these reasons when it asks whether the app may read a disk or folder, or control another app.
FOLDERS="The apps that Game Studio builds and tests can be here. It reads and changes only the folders of apps you added."
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Game Studio</string>
<key>CFBundleDisplayName</key><string>Game Studio</string>
<key>CFBundleIdentifier</key><string>local.game-studio.app</string>
<key>CFBundleExecutable</key><string>StudioApp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>$FOLDERS</string>
<key>NSNetworkVolumesUsageDescription</key><string>$FOLDERS</string>
<key>NSDocumentsFolderUsageDescription</key><string>$FOLDERS</string>
<key>NSDesktopFolderUsageDescription</key><string>$FOLDERS</string>
<key>NSDownloadsFolderUsageDescription</key><string>$FOLDERS</string>
<key>NSAppleEventsUsageDescription</key><string>Game Studio asks for your decisions in dialogs, opens commands in Terminal, and sends the notifications you turned on through Messages.</string>
</dict></plist>
PLIST
# Bundle the embedding model for semantic search when embed_model.sh has prepared one (it is not in git); without it search is keyword-only.
if [ -f "$GS_HOME/models/embed/info.json" ]; then cp -R "$GS_HOME/models/embed" "$APP/Contents/Resources/embed"; else echo "note: no embedding model (run ./embed_model.sh for semantic search)"; fi
# The app carries what it needs from this repo (scaffolding scripts and templates, manuals, VS Code extension source, model
# installer) in the repo's own layout, so it works on a Mac that has no checkout. Config.toolkit() falls back to this copy.
TK="$APP/Contents/Resources/toolkit"
mkdir -p "$TK/plugins" "$TK/studio/app" "$TK/docs"
rsync -a --exclude tests --exclude __pycache__ --exclude .DS_Store "$REPO/plugins/game-studio" "$TK/plugins/"
rsync -a --exclude '*.vsix' --exclude .gitignore --exclude .DS_Store "$REPO/studio/vscode-mcp" "$TK/studio/"
cp "$REPO/studio/README.md" "$TK/studio/"; cp -R "$REPO/docs/studio" "$TK/docs/"; cp embed_model.sh "$TK/studio/app/"
# Stamp the code this build came from; the app shows it and warns when the folder has moved on.
{ git rev-parse --short HEAD 2>/dev/null | tr -d '\n'; if [ -n "$(git status --porcelain 2>/dev/null)" ]; then printf ' + uncommitted changes'; fi; if [ -n "$SWILCHAIN_PATH" ]; then printf ' + local SwilChain'; fi; } > "$APP/Contents/Resources/commit" || true
# And the SwilChain it was built with: the pinned release, or the local checkout's commit.
if [ -z "$SWILCHAIN_PATH" ]; then python3 -c 'import json; p=[p for p in json.load(open("Package.resolved"))["pins"] if p["identity"]=="swilchain-public"][0]["state"]; print(p.get("version"), p["revision"][:7])'
else printf 'local %s %s\n' "$SWILCHAIN_PATH" "$(git -C "$SWILCHAIN_PATH" rev-parse --short HEAD 2>/dev/null)"; fi > "$APP/Contents/Resources/swilchain" || true
# A stable identity keeps Xcode's MCP approval of `studio` across rebuilds (ad-hoc signatures change every build).
# A shared build is signed with a Developer ID when there is one (hardened runtime, ready for notarization), else ad hoc:
# an Apple Development certificate means nothing on another Mac and would put the owner's name and email in the app.
if [ "$PACKAGE" = 1 ]; then
  SIGN_ID="${STUDIO_SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
  if [ -n "$SIGN_ID" ]; then codesign --force --deep --options runtime --timestamp -s "$SIGN_ID" "$APP" >/dev/null 2>&1 || { echo "FAIL: codesign with $SIGN_ID"; exit 1; }
  else codesign --force --deep -s - "$APP" >/dev/null 2>&1 || { echo "FAIL: codesign"; exit 1; }; fi
else
  SIGN_ID="${STUDIO_SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
  codesign --force --deep -s "${SIGN_ID:--}" "$APP" >/dev/null 2>&1 || codesign --force --deep -s - "$APP" >/dev/null 2>&1 || { echo "FAIL: codesign"; exit 1; }
fi
if [ "$PACKAGE" = 1 ]; then
  DMG="dist/Game Studio.dmg"; STAGE="$SCRATCH/dmg"; mkdir -p "$STAGE"
  ditto "$APP" "$STAGE/Game Studio.app"; ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "Game Studio" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null || { echo "FAIL: hdiutil"; exit 1; }
  # Notarize when a Developer ID signed it and a notarytool keychain profile is named; then it opens on any Mac without a warning.
  if [ -n "$SIGN_ID" ] && [ -n "${STUDIO_NOTARY_PROFILE:-}" ]; then
    codesign --force --timestamp -s "$SIGN_ID" "$DMG" >/dev/null 2>&1
    xcrun notarytool submit "$DMG" --keychain-profile "$STUDIO_NOTARY_PROFILE" --wait 2>&1 | tail -3
    xcrun stapler staple "$DMG" >/dev/null 2>&1 && echo "notarized: yes" || echo "WARN: notarization did not complete; the other Mac will need 'Open Anyway'"
  else
    echo "note: not notarized; on the other Mac open it once via System Settings > Privacy & Security > Open Anyway"
  fi
  echo "package: $(pwd)/$DMG ($(du -sh "$DMG" | cut -f1), $(lipo -archs "$APP/Contents/MacOS/StudioApp"))"
fi
if [ "$INSTALL" = 1 ]; then
  # The built CLI must at least start before it replaces the working one.
  GAME_STUDIO_HOME="$SCRATCH/gshome" "$APP/Contents/MacOS/studio" help >/dev/null 2>&1 || { echo "FAIL: the new build does not start; the installed app was left as it is"; exit 1; }
  DEST="$HOME/Applications/Game Studio.app"; NEW="$HOME/Applications/.Game Studio.new.app"; PREV="$GS_HOME/backups/previous-app"
  mkdir -p "$HOME/Applications" "$GS_HOME/backups"
  rm -rf "$NEW" "$PREV.new"; cp -R "$APP" "$NEW"
  # Keep the app being replaced with the data it leaves, and a recovery script that needs no working app:
  # backups/restore_app.sh previous [--data]
  if [ -d "$DEST" ]; then
    mkdir -p "$PREV.new"; DATA="$GS_HOME/studio"
    if [ -f "$DATA/studio.db" ]; then
      (cd "$PREV.new" && umask 077 && /usr/bin/sqlite3 "$DATA/studio.db" "VACUUM INTO 'studio.db'" && { [ ! -f "$DATA/config.json" ] || cp "$DATA/config.json" .; }) \
        || { rm -rf "$NEW" "$PREV.new"; echo "FAIL: could not copy the studio's data (is the disk full?); the installed app was left as it is"; exit 1; }
    fi
    # From here on restore_app.sh finds the replaced app, also when the install is cut off between the two renames.
    rm -rf "$PREV"; mv "$PREV.new" "$PREV"; mv "$DEST" "$PREV/"
    mv "$NEW" "$DEST" || { mv "$PREV/Game Studio.app" "$DEST"; echo "FAIL: could not put the new app in place; the installed app was put back"; exit 1; }
  else mv "$NEW" "$DEST"; fi
  cp restore_app.sh "$GS_HOME/backups/restore_app.sh" && chmod +x "$GS_HOME/backups/restore_app.sh"
  UNPUSHED="$(git rev-list --count '@{upstream}..HEAD' 2>/dev/null || echo 0)"
  [ "$UNPUSHED" != 0 ] && echo "WARN: $UNPUSHED commits are not pushed; this disk holds the only copy"
  pgrep -x StudioApp >/dev/null && echo "note: Game Studio is open; quit it and open it again to use this version"
  echo "OK: installed $DEST, version $VERSION ($BUILD)$([ -d "$PREV" ] && echo "; the previous app and its data are in $PREV")"
else
  echo "OK: built $(pwd)/$APP"
fi
