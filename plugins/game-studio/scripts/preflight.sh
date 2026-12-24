#!/usr/bin/env bash
# Check toolchain, certs, credentials and store config for release targets; prints only what's missing. Usage: preflight [platform...]
. "$(dirname "$0")/_lib.sh"; R="$(proj_root)"; cd "$R"
PLATS="$*"
[ $# -eq 0 ] && PLATS="$($GS get platforms | python3 -c 'import json,sys;print(" ".join(json.load(sys.stdin)))')"
miss=0; seen=""
m() { case "$seen" in *"|$1|"*) return;; esac; seen="$seen|$1|"; echo "MISSING: $1"; miss=$((miss+1)); }
has() { command -v "$1" >/dev/null 2>&1; }
IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"

ID="$($GS get bundle_id)"
[ -n "$ID" ] || m "bundle_id -> gs set bundle_id com.you.game"
if [ "$($GS get engine)" != swift ]; then  # an Xcode project needs neither Godot nor its presets and icon files
  [ -n "$GODOT_BIN" ] || m "godot -> brew install --cask godot"
  if [ -n "$GODOT_BIN" ]; then
    V="$("$GODOT_BIN" --version 2>/dev/null | sed -E 's/^([0-9]+\.[0-9]+(\.[0-9]+)?)\.([a-z]+[0-9]*).*/\1.\3/')"
    [ -d "$HOME/Library/Application Support/Godot/export_templates/$V" ] || m "Godot export templates $V -> Editor > Manage Export Templates (or download .tpz)"
  fi
  [ -f export_presets.cfg ] || m "export_presets.cfg (copy from template / create in editor)"
  [ -f assets/icons/icon_1024.png ] || m "assets/icons/icon_1024.png -> gs run make_icons <1024 master>"
fi

apple=0; for p in $PLATS; do case $p in ios|ipados|macos-*) apple=1;; esac; done
if [ $apple -eq 1 ]; then
  case "$ID" in com.example.*) m "your own app identifier instead of the placeholder $ID (it cannot change after the first upload) -> studio bundle <app> <id>, or gs set bundle_id and the project's build settings";; esac
  xcodebuild -version >/dev/null 2>&1 || m "Xcode (full app, not CLT) -> App Store, then sudo xcode-select -s /Applications/Xcode.app"
  for v in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH APPLE_TEAM_ID; do [ -n "${!v:-}" ] || m "Apple account not connected ($v) -> gs run apple_auth <issuer-id>"; done
  [ -n "${ASC_KEY_PATH:-}" ] && [ ! -f "${ASC_KEY_PATH}" ] && m "file \$ASC_KEY_PATH not found"
  [ -n "$($GS get release.privacy_url)" ] || m "privacy policy URL -> gs set release.privacy_url https://..."
fi
for p in $PLATS; do case $p in
  ios|ipados) echo "$IDS" | grep -q "Apple Distribution" || m "Apple Distribution cert (Xcode > Settings > Accounts > Manage Certificates)";;
  macos-appstore)
    echo "$IDS" | grep -q "Apple Distribution\|3rd Party Mac Developer Application" || m "Apple Distribution cert (mac app store)"
    security find-identity -v 2>/dev/null | grep -q "Installer" || m "Mac Installer Distribution cert";;
  macos-direct|steam-mac)
    echo "$IDS" | grep -q "Developer ID Application" || m "Developer ID Application cert (needed for notarization)";;
esac; done
case " $PLATS " in *" steam-"*)
  has steamcmd || m "steamcmd -> brew install --cask steamcmd"
  [ -n "${STEAM_BUILDER_USER:-}" ] || m "env STEAM_BUILDER_USER (dedicated builder account; log in once interactively: steamcmd +login USER +quit)"
  [ -n "$($GS get release.steam.app_id)" ] || m "Steam app id -> gs set release.steam.app_id N (Steamworks > App Admin)"
  [ -n "$($GS get release.steam.depots)" ] || m 'Steam depots -> gs set release.steam.depots {"win":N,"mac":N,"linux":N}';;
esac
[ $miss -eq 0 ] && echo "PREFLIGHT OK ($PLATS)" || { echo "$miss item(s) missing for: $PLATS"; exit 1; }
