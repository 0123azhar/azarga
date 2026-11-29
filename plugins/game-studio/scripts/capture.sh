#!/usr/bin/env bash
# Record frames with Godot Movie Maker for screenshots/trailers (needs a display). Usage: capture <res://scene.tscn> [seconds=10] [WxH=1920x1080] [every=30]
. "$(dirname "$0")/_lib.sh"; need_godot; R="$(proj_root)"
SCENE="${1:?res://scene.tscn}"; SEC="${2:-10}"; RES="${3:-1920x1080}"; EVERY="${4:-30}"
O="$R/build/capture/$(date +%Y%m%d-%H%M%S)-${RES}"; mkdir -p "$O"
"$GODOT_BIN" --path "$R" --resolution "$RES" --fixed-fps 30 --write-movie "$O/f.png" --quit-after $((SEC*30)) "$SCENE" >"$O/log.txt" 2>&1 || { echo "CAPTURE FAIL"; errors_of "$O/log.txt"; exit 1; }
n=0; for f in "$O"/f*.png; do n=$((n+1)); [ $((n % EVERY)) -eq 0 ] || rm "$f"; done
echo "CAPTURE OK -> $O ($(ls "$O"/*.png 2>/dev/null | wc -l | tr -d ' ') stills). Trailer: use .avi output (--write-movie out.avi) then ffmpeg -i out.avi -c:v libx264 -pix_fmt yuv420p trailer.mp4"
