#!/usr/bin/env bash
# Export a release build for one Godot export preset. Usage: build "PRESET NAME" [out-path]  (no args: list presets)
. "$(dirname "$0")/_lib.sh"; need_godot; R="$(proj_root)"
if [ $# -eq 0 ]; then grep -E '^name=' "$R/export_presets.cfg" | cut -d'"' -f2; exit 0; fi
P="$1"; OUT="${2:-}"
if [ -z "$OUT" ]; then
  OUT="$(awk -v p="$P" -F'"' '$0=="name=\""p"\""{f=1} f&&/^export_path=/{print $2; exit}' "$R/export_presets.cfg")"
fi
[ -n "$OUT" ] || { echo "no export_path for preset '$P'; pass out-path" >&2; exit 1; }
case "$OUT" in /*) ;; *) OUT="$R/$OUT";; esac
mkdir -p "$(dirname "$OUT")"
(cd "$R" && $GS stamp >/dev/null)
LOG="$(mktemp -t gs-build)"
"$GODOT_BIN" --headless --path "$R" --export-release "$P" "$OUT" >"$LOG" 2>&1; code=$?
errs="$(errors_of "$LOG")"
if [ $code -ne 0 ] || [ ! -e "$OUT" ]; then echo "BUILD FAIL '$P' exit=$code"; echo "$errs"; echo "log: $LOG"; exit 1; fi
[ -n "$errs" ] && { echo "build warnings:"; echo "$errs" | head -8; }
echo "BUILD OK '$P' -> $OUT ($(du -sh "$OUT" | cut -f1)) $(cd "$R" && $GS version)"
