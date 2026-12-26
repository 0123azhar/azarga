#!/bin/bash
# Build Azarga.app (window app + studio CLI inside) into dist/. Usage: studio/app/build_app.sh [--install] [--package]  (--install runs every test first, unless these files have passed on this Mac, and refuses on failure; SWILCHAIN_PATH=<checkout> builds against a local SwilChain instead of the pinned one; then copies it to ~/Applications; --package makes a universal build and, for other Macs, dist/Azarga-VERSION.dmg and .zip: signed with your Developer ID and notarized once the certificate is there and STUDIO_NOTARY_PROFILE names a profile of notarytool)
set -euo pipefail
cd "$(dirname "$0")"
NAME="Azarga"; OLD="Game Studio"                                  # OLD: what the app was called until December 2026
BUNDLE="${STUDIO_BUNDLE_ID:-io.github.0123azhar.azarga}"         # a build of your own that you give away needs its own (TRADEMARKS.md)
INSTALL=0; PACKAGE=0; ARCH=""
for a in "$@"; do case "$a" in --install) INSTALL=1;; --package) PACKAGE=1; ARCH="--arch arm64 --arch x86_64";; *) echo "FAIL: unknown option $a"; exit 1;; esac; done
GS_HOME="${GAME_STUDIO_HOME:-$HOME/.game-studio}"; REPO="$(cd ../.. && pwd)"
SCRATCH="$(mktemp -d)"; trap 'rm -rf "$SCRATCH"' EXIT
# SwilChain comes pinned from Package.resolved (github.com/0123azhar/swilchain-public); the build never rewrites the pin.
# SWILCHAIN_PATH=<checkout> builds against a local checkout instead (see Package.swift); such a build is marked in the app.
SWILCHAIN_PATH="${SWILCHAIN_PATH:-}"; RESOLVE=""
if [ -z "$SWILCHAIN_PATH" ]; then
  RESOLVE="--disable-automatic-resolution"
  ./resolve.sh > "$SCRATCH/resolve.log" 2>&1 || { tail -5 "$SCRATCH/resolve.log"
    echo "FAIL: cannot get the pinned SwilChain (needs GitHub access, or the SwiftPM cache from an earlier online build)"; exit 1; }
else
  echo "note: building against the local SwilChain at $SWILCHAIN_PATH, not the pinned release"
fi
# Guard rail: nothing replaces the installed app unless the whole test suite passes. No flag skips this.
# Tests and the smoke run below get a scratch home, so they can never touch the real studio data.
if [ "$INSTALL" = 1 ]; then
  # A local SwilChain checkout has its own tests; they gate the install too. Files that passed on this Mac are not tested a second time.
  # STUDIO_STRICT= : a warning of a newer Xcode does not keep anybody from installing.
  if [ -n "$SWILCHAIN_PATH" ]; then GATE=(local "$SWILCHAIN_PATH"); else GATE=(pinned --if-new); fi
  STUDIO_STRICT= ./check.sh "${GATE[@]}" || { echo "FAIL: the tests did not pass; the installed app was left as it is"; exit 1; }
fi
INTO=(); [ -z "${STUDIO_BUILD:-}" ] || INTO=(--scratch-path "$STUDIO_BUILD")          # the folder whose SwilChain resolve.sh has just proven
# shellcheck disable=SC2086
swift build -c release $ARCH $RESOLVE ${INTO[@]+"${INTO[@]}"} 2>&1 | tail -3
# shellcheck disable=SC2086
BIN="$(swift build -c release $ARCH $RESOLVE ${INTO[@]+"${INTO[@]}"} --show-bin-path)"
APP="dist/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/StudioApp" "$BIN/studio" "$APP/Contents/MacOS/"
cp AppIcon.icns "$APP/Contents/Resources/"        # drawn by icon.swift
VERSION="$(plutil -extract version raw -o - "$REPO/plugins/game-studio/.claude-plugin/plugin.json")"; BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
# macOS shows these reasons when it asks whether the app may read a disk or folder, or control another app.
FOLDERS="The apps that $NAME builds and tests can be here. It reads and changes only the folders of apps you added."
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleIdentifier</key><string>$BUNDLE</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>StudioApp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>$(sed -n 3p "$REPO/LICENSE.txt" | sed -E 's/\(c\)/©/; s/ \([^)]*\)//'). MIT License.</string>
<key>NSRemovableVolumesUsageDescription</key><string>$FOLDERS</string>
<key>NSNetworkVolumesUsageDescription</key><string>$FOLDERS</string>
<key>NSDocumentsFolderUsageDescription</key><string>$FOLDERS</string>
<key>NSDesktopFolderUsageDescription</key><string>$FOLDERS</string>
<key>NSDownloadsFolderUsageDescription</key><string>$FOLDERS</string>
<key>NSAppleEventsUsageDescription</key><string>$NAME asks for your decisions in dialogs, opens commands in Terminal, and sends the notifications you turned on through Messages.</string>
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
cp "$REPO/studio/README.md" "$TK/studio/"; cp -R "$REPO/docs/studio" "$TK/docs/"; cp embed_model.sh restore_app.sh "$TK/studio/app/"
# Whoever gets the app gets the licences of what is in it.
mkdir -p "$APP/Contents/Resources/licences"; cp "$REPO/LICENSE.txt" "$REPO/NOTICE.md" "$REPO/TRADEMARKS.md" "$APP/Contents/Resources/licences/"
for f in "${SWILCHAIN_PATH:-${STUDIO_BUILD:-.build}/checkouts/swilchain-public}"/LICENSE*; do [ ! -f "$f" ] || cp "$f" "$APP/Contents/Resources/licences/SwilChain-$(basename "$f")"; done
# Stamp the code this build came from; the app shows it and warns when the folder has moved on.
{ git rev-parse --short HEAD 2>/dev/null | tr -d '\n'; if [ -n "$(git status --porcelain 2>/dev/null)" ]; then printf ' + uncommitted changes'; fi; if [ -n "$SWILCHAIN_PATH" ]; then printf ' + local SwilChain'; fi; } > "$APP/Contents/Resources/commit" || true
# And the SwilChain it was built with: the pinned release, or the local checkout's commit.
if [ -z "$SWILCHAIN_PATH" ]; then python3 -c 'import json; p=[p for p in json.load(open("Package.resolved"))["pins"] if p["identity"]=="swilchain-public"][0]["state"]; print(p.get("version"), p["revision"][:7])'
else printf 'local %s %s\n' "$SWILCHAIN_PATH" "$(git -C "$SWILCHAIN_PATH" rev-parse --short HEAD 2>/dev/null)"; fi > "$APP/Contents/Resources/swilchain" || true
# A stable identity keeps Xcode's MCP approval of `studio` across rebuilds (ad-hoc signatures change every build).
# A shared build takes a Developer ID or none: an Apple Development certificate means nothing on another Mac and would put the owner's name and email in the app.
# The hardened runtime is on in every build, so that what works here works in the download, too.
identity() { security find-identity -v -p codesigning 2>/dev/null | awk -F'"' "/$1/ {print \$2; exit}"; }
if [ "$PACKAGE" = 1 ]; then SIGN_ID="${STUDIO_SIGN_ID:-$(identity 'Developer ID Application')}"; else SIGN_ID="${STUDIO_SIGN_ID:-$(identity 'Apple Development|Developer ID Application')}"; fi
sign() {                                                                    # the command inside first, then the app around it
  local with=(--force --options runtime --entitlements Azarga.entitlements -s "${1:--}")
  if [ "$PACKAGE" = 1 ] && [ -n "$1" ]; then with+=(--timestamp); fi
  codesign "${with[@]}" --identifier "$BUNDLE.studio" "$APP/Contents/MacOS/studio" 2>> "$SCRATCH/sign.log" && codesign "${with[@]}" "$APP" 2>> "$SCRATCH/sign.log"
}
if ! sign "$SIGN_ID"; then
  if [ "$PACKAGE" = 1 ] || [ -z "$SIGN_ID" ]; then cat "$SCRATCH/sign.log"; echo "FAIL: codesign with ${SIGN_ID:-no identity}"; exit 1; fi
  sign "" || { cat "$SCRATCH/sign.log"; echo "FAIL: codesign"; exit 1; }           # for this Mac alone, a certificate that has expired is no reason to stop
fi
codesign --verify --strict --deep "$APP" 2> "$SCRATCH/sign.log" || { cat "$SCRATCH/sign.log"; echo "FAIL: the signature of $APP is not whole"; exit 1; }
if [ "$PACKAGE" = 1 ]; then
  ZIP="dist/$NAME-$VERSION.zip"; DMG="dist/$NAME-$VERSION.dmg"; STAGE="$SCRATCH/dmg"; rm -f dist/"$NAME"-*.zip dist/"$NAME"-*.dmg dist/"$NAME"-*.cdx.json
  OFFICIAL=0; case "$SIGN_ID" in "Developer ID Application"*) [ -z "${STUDIO_NOTARY_PROFILE:-}" ] || OFFICIAL=1;; esac
  # Apple looks through FILE and keeps a ticket for it; stapled to PART it opens on a Mac without a network, too. A refusal comes with Apple's reasons.
  notarize() {
    echo "Apple is looking through $(basename "$1")..."
    xcrun notarytool submit "$1" --keychain-profile "$STUDIO_NOTARY_PROFILE" --wait --output-format json > "$SCRATCH/notary.json" 2> "$SCRATCH/notary.log" || true
    local id state
    id="$(plutil -extract id raw -o - "$SCRATCH/notary.json" 2>/dev/null || true)"; state="$(plutil -extract status raw -o - "$SCRATCH/notary.json" 2>/dev/null || true)"
    if [ "$state" != Accepted ]; then
      tail -5 "$SCRATCH/notary.log"; [ -z "$id" ] || xcrun notarytool log "$id" --keychain-profile "$STUDIO_NOTARY_PROFILE" 2>/dev/null | head -40
      echo "FAIL: Apple did not notarize $(basename "$1") (${state:-no answer})"; exit 1
    fi
    xcrun stapler staple "$2" > "$SCRATCH/notary.log" 2>&1 || { tail -3 "$SCRATCH/notary.log"; echo "FAIL: could not staple the ticket to $2"; exit 1; }
  }
  pack() { rm -f "$ZIP"; ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"; }
  pack
  if [ "$OFFICIAL" = 1 ]; then notarize "$ZIP" "$APP"; pack; fi              # packed again, now with the ticket inside
  mkdir -p "$STAGE"; ditto "$APP" "$STAGE/$NAME.app"; ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null || { echo "FAIL: hdiutil"; exit 1; }
  if [ "$OFFICIAL" = 1 ]; then
    codesign --force --timestamp -s "$SIGN_ID" "$DMG" 2> "$SCRATCH/sign.log" || { cat "$SCRATCH/sign.log"; echo "FAIL: codesign of the disk image"; exit 1; }
    notarize "$DMG" "$DMG"
    spctl --assess --type execute "$APP" 2> "$SCRATCH/sign.log" || { cat "$SCRATCH/sign.log"; echo "FAIL: this Mac would not open the app"; exit 1; }
  fi
  ./release_files.py "$APP" "$ZIP" "$DMG" $([ "$OFFICIAL" = 0 ] || echo --official) || exit 1
  if [ "$OFFICIAL" = 1 ]; then echo "notarized: yes, it opens on any Mac with macOS 14 or later"
  else
    echo "note: only for Macs of your own: there it opens once via System Settings > Privacy & Security > Open Anyway. To give it to others you need"
    case "$SIGN_ID" in "Developer ID Application"*) ;; *) echo "  - a \"Developer ID Application\" certificate: Xcode > Settings > Accounts > your team > Manage Certificates > +";; esac
    [ -n "${STUDIO_NOTARY_PROFILE:-}" ] || echo "  - a profile for Apple's check: xcrun notarytool store-credentials azarga, then STUDIO_NOTARY_PROFILE=azarga $0 --package"
  fi
  echo "package: $(pwd)/$DMG ($(du -sh "$DMG" | cut -f1 | tr -d ' '), $(lipo -archs "$APP/Contents/MacOS/StudioApp"))"
fi
if [ "$INSTALL" = 1 ]; then
  # The built CLI must at least start before it replaces the working one.
  GAME_STUDIO_HOME="$SCRATCH/gshome" "$APP/Contents/MacOS/studio" help >/dev/null 2>&1 || { echo "FAIL: the new build does not start; the installed app was left as it is"; exit 1; }
  DEST="$HOME/Applications/$NAME.app"; NEW="$HOME/Applications/.$NAME.new.app"; PREV="$GS_HOME/backups/previous-app"; LINK="$HOME/Applications/$OLD.app"
  if [ -d "$DEST" ]; then BEFORE="$DEST"; elif [ -d "$LINK" ] && [ ! -L "$LINK" ]; then BEFORE="$LINK"; else BEFORE=""; fi
  mkdir -p "$HOME/Applications" "$GS_HOME/backups"
  rm -rf "$NEW" "$PREV.new"; cp -R "$APP" "$NEW"
  # Keep the app being replaced with the data it leaves, and a recovery script that needs no working app:
  # backups/restore_app.sh previous [--data]
  if [ -n "$BEFORE" ]; then
    mkdir -p "$PREV.new"; DATA="$GS_HOME/studio"
    if [ -f "$DATA/studio.db" ]; then
      (cd "$PREV.new" && umask 077 && /usr/bin/sqlite3 "$DATA/studio.db" "VACUUM INTO 'studio.db'" && { [ ! -f "$DATA/config.json" ] || cp "$DATA/config.json" .; }) \
        || { rm -rf "$NEW" "$PREV.new"; echo "FAIL: could not copy the studio's data (is the disk full?); the installed app was left as it is"; exit 1; }
    fi
    # From here on restore_app.sh finds the replaced app, also when the install is cut off between the two renames.
    rm -rf "$PREV"; mv "$PREV.new" "$PREV"; mv "$BEFORE" "$PREV/"
    mv "$NEW" "$DEST" || { mv "$PREV/$(basename "$BEFORE")" "$BEFORE"; echo "FAIL: could not put the new app in place; the installed app was put back"; exit 1; }
  else mv "$NEW" "$DEST"; fi
  # Other apps know the command by the path that it had under the old name.
  if [ "$BEFORE" = "$LINK" ] || [ -L "$LINK" ]; then ln -sfn "$NAME.app" "$LINK"; fi
  cp restore_app.sh "$GS_HOME/backups/restore_app.sh" && chmod +x "$GS_HOME/backups/restore_app.sh"
  UNPUSHED="$(git rev-list --count '@{upstream}..HEAD' 2>/dev/null || echo 0)"
  [ "$UNPUSHED" != 0 ] && echo "WARN: $UNPUSHED commits are not pushed; this disk holds the only copy"
  pgrep -x StudioApp >/dev/null && echo "note: $NAME is open; quit it and open it again to use this version"
  echo "OK: installed $DEST, version $VERSION ($BUILD)$([ -d "$PREV" ] && echo "; the previous app and its data are in $PREV")"
else
  echo "OK: built $(pwd)/$APP"
fi
