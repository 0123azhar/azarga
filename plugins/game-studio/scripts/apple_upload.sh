#!/usr/bin/env bash
# Archive+upload to App Store Connect/TestFlight. Usage: apple_upload ios <dir with Godot-exported .xcodeproj> | macos <file.pkg>
. "$(dirname "$0")/_lib.sh"; R="$(proj_root)"
need_env ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH APPLE_TEAM_ID
LOG="$(mktemp -t gs-apple)"
fail() { echo "UPLOAD FAIL ($1)"; grep -E "error:|ERROR|\*\* .* FAILED|Provisioning|No signing" "$LOG" | sort -u | head -20; echo "log: $LOG"; exit 1; }
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
case "${1:-}" in
ios|ipados)
  PROJ="$(find "${2:?export dir}" -maxdepth 1 -name '*.xcodeproj' | head -1)"
  [ -n "$PROJ" ] || { echo "no .xcodeproj in $2 (export iOS preset with 'Export Project Only')"; exit 1; }
  SCHEME="$(basename "$PROJ" .xcodeproj)"; B="$R/build/ios"; mkdir -p "$B"
  sed "s/{{TEAM_ID}}/$APPLE_TEAM_ID/" "$TK/templates/apple/ExportOptions.plist" >"$B/ExportOptions.plist"
  xcodebuild -project "$PROJ" -scheme "$SCHEME" -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$B/$SCHEME.xcarchive" archive "${AUTH[@]}" DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_STYLE=Automatic >"$LOG" 2>&1 || fail archive
  xcodebuild -exportArchive -archivePath "$B/$SCHEME.xcarchive" -exportOptionsPlist "$B/ExportOptions.plist" \
    -exportPath "$B/upload" "${AUTH[@]}" >>"$LOG" 2>&1 || fail export/upload
  echo "UPLOAD OK ios $(cd "$R" && $GS version) -> App Store Connect (processing 10-30 min, then TestFlight)";;
macos)
  PKG="${2:?pkg path}"; KD="$HOME/.appstoreconnect/private_keys"
  [ -f "$KD/AuthKey_$ASC_KEY_ID.p8" ] || ( umask 077; mkdir -p "$KD" && cp "$ASC_KEY_PATH" "$KD/AuthKey_$ASC_KEY_ID.p8" ) || fail "copy key to $KD"
  xcrun altool --validate-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" >"$LOG" 2>&1 || fail validate
  xcrun altool --upload-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" >>"$LOG" 2>&1 || fail upload
  echo "UPLOAD OK macos $(cd "$R" && $GS version) -> App Store Connect";;
*) echo "usage: apple_upload ios <xcodeproj dir> | macos <pkg>"; exit 1;;
esac
