#!/usr/bin/env bash
# Import + headless smoke run + unit tests (GUT/gdUnit4 if present). Prints only failures. Usage: check [frames=300]
. "$(dirname "$0")/_lib.sh"; need_godot; R="$(proj_root)"
LOG="$(mktemp -t gs-check)"; fail=0
"$GODOT_BIN" --headless --path "$R" --import >"$LOG.import" 2>&1 || "$GODOT_BIN" --headless --path "$R" --editor --quit >"$LOG.import" 2>&1
"$GODOT_BIN" --headless --path "$R" --quit-after "${1:-300}" >"$LOG" 2>&1; code=$?
errs="$(errors_of "$LOG")"
if [ $code -ne 0 ] || [ -n "$errs" ]; then echo "SMOKE FAIL exit=$code"; echo "$errs"; fail=1
elif ! grep -q BOOT_OK "$LOG"; then echo "SMOKE WARN: BOOT_OK marker not printed by main scene"; else echo "SMOKE OK"; fi
if [ -d "$R/addons/gut" ]; then
  "$GODOT_BIN" --headless --path "$R" -s addons/gut/gut_cmdln.gd -gdir=res://tests -ginclude_subdirs -gexit >"$LOG.t" 2>&1 || fail=1
  grep -E "^(Passing|Failing|Pending|Asserts|Tests)|\[Failed\]|FAILED" "$LOG.t" | head -30
elif [ -d "$R/addons/gdUnit4" ]; then
  "$GODOT_BIN" --headless --path "$R" -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd -a res://tests --ignoreHeadlessMode >"$LOG.t" 2>&1 || fail=1
  grep -E "Statistics|FAILED|failed" "$LOG.t" | head -30
else echo "TESTS: none (add GUT to addons/gut)"; fi
STAMP="$(date '+%Y-%m-%d %H:%M') $(cd "$R" && git rev-parse --short HEAD 2>/dev/null)"
if [ $fail -eq 0 ]; then (cd "$R" && $GS set quality.check "OK $STAMP" >/dev/null); echo "CHECK OK"
else (cd "$R" && $GS set quality.check "FAIL $STAMP" >/dev/null); echo "CHECK FAIL (logs: $LOG*)"; exit 1; fi
