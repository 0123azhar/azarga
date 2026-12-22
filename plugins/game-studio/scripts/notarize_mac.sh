#!/usr/bin/env bash
# Notarize + staple a Developer-ID-signed macOS .app/.zip/.dmg/.pkg (Steam & direct builds). Usage: notarize_mac <path>
. "$(dirname "$0")/_lib.sh"
need_env ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH
F="${1:?path}"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; SUB="$F"
KEY=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
if [[ "$F" == *.app ]]; then SUB="$T/$(basename "$F" .app).zip"; ditto -c -k --keepParent "$F" "$SUB"; fi
if [[ "$F" == *.app ]] && ! codesign --verify --deep --strict "$F" 2>/dev/null; then
  echo "codesign verify failed: sign with Developer ID + hardened runtime first"; exit 1
fi
OUT="$(xcrun notarytool submit "$SUB" "${KEY[@]}" --wait --output-format json 2>&1)"
ST="$(printf '%s' "$OUT" | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d.get("status",""),d.get("id",""))' 2>/dev/null)"
set -- $ST
if [ "${1:-}" != "Accepted" ]; then
  echo "NOTARIZE FAIL ${1:-?}"; [ -n "${2:-}" ] && xcrun notarytool log "$2" "${KEY[@]}" 2>/dev/null | grep -E '"(message|path)"' | head -20
  [ -z "${2:-}" ] && echo "$OUT" | tail -5; exit 1
fi
case "$F" in
  *.app|*.dmg|*.pkg) xcrun stapler staple "$F" >/dev/null || { echo "NOTARIZE FAIL (accepted, but the ticket was not stapled to $F; run it again)"; exit 1; }
                     echo "NOTARIZED+STAPLED $F";;
  *.zip) ditto -x -k "$F" "$T/x" && APP="$(find "$T/x" -maxdepth 2 -name '*.app' | head -1)"
         if [ -n "$APP" ] && xcrun stapler staple "$APP" >/dev/null; then (cd "$(dirname "$APP")" && ditto -c -k --keepParent "$(basename "$APP")" "$T/re.zip") && mv "$T/re.zip" "$F"; echo "NOTARIZED+STAPLED (re-zipped) $F"
         else echo "NOTARIZED $F (no .app to staple)"; fi;;
esac
