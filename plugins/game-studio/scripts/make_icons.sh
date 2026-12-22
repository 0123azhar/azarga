#!/usr/bin/env bash
# Build all app icons from one 1024x1024 PNG master (iOS/macOS .icns/Windows .ico/Godot icon). Usage: make_icons <master.png>
. "$(dirname "$0")/_lib.sh"; R="$(proj_root)"
M="${1:?1024x1024 png}"; O="$R/assets/icons"; mkdir -p "$O"
fail() { echo "ICONS FAIL ($1)"; exit 1; }
W="$(sips -g pixelWidth "$M" 2>/dev/null | awk '/pixelWidth/{print $2}')"
case "$W" in 1024) ;; ''|*[!0-9]*) fail "not an image: $M";; *) echo "warn: master is ${W}px wide, expected 1024";; esac
# App Store icon must have no alpha: round-trip through JPEG
sips -s format jpeg "$M" --out "$O/.tmp.jpg" >/dev/null && sips -s format png "$O/.tmp.jpg" --out "$O/icon_1024.png" >/dev/null && rm "$O/.tmp.jpg" || fail "cannot write $O/icon_1024.png"
cp "$M" "$R/icon.png" || fail "cannot write $R/icon.png"
I="$O/icon.iconset"; mkdir -p "$I"
for s in 16 32 128 256 512; do
  sips -z $s $s "$M" --out "$I/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$M" --out "$I/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$I" -o "$O/icon.icns" && rm -rf "$I" || fail "iconutil made no icon.icns from $I"
if command -v magick >/dev/null; then magick "$M" -define icon:auto-resize=256,128,64,48,32,16 "$O/icon.ico"; else echo "note: no ImageMagick -> skipped icon.ico (brew install imagemagick)"; fi
echo "ICONS OK -> $O (icon_1024.png no-alpha, icon.icns$( [ -f "$O/icon.ico" ] && echo ', icon.ico')); res://icon.png updated"
