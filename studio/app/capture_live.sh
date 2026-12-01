#!/bin/bash
# Live capture exchange against a running Studio started with STUDIO_CAPTURE_LIVE=0. Usage: studio/app/capture_live.sh [GAME_STUDIO_HOME]  (begin the build-log fixture held at A's second attempt, state, why, cost, release, finish)
set -euo pipefail
H="${1:-${GAME_STUDIO_HOME:-$HOME/.game-studio}}"
L="$H/captures/live.json"
fail() { echo "FAIL: $1"; exit 1; }
[ -s "$L" ] || fail "no live route: start Studio with STUDIO_CAPTURE_LIVE=0 GAME_STUDIO_HOME=$H"
P=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$L")
T=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$L")
c() { curl -sf -X "$1" -H "Authorization: Bearer $T" "http://127.0.0.1:$P$2" || fail "$1 $2"; }
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
c POST "/capture/fixture/begin?hold=1" >/dev/null
for _ in $(seq 1 100); do [ "$(c GET /capture/state | j 'd["fixture"]["held"]')" = True ] && break; sleep 0.1; done
S=$(c GET /capture/state)
[ "$(echo "$S" | j 'd["fixture"]["held"]')" = True ] || fail "the fixture did not reach A's second attempt: $S"
echo "$S" | j '"held: active=%s events=%s selected=%s" % (d["fixture"]["active"], d["fixture"]["events"], d["fixture"]["selected"])'
A2=$(echo "$S" | j 'd["fixture"]["selected"]["a_second"]')
c GET "/capture/why?event=$A2" | j '"why: " + d["text"]'
c GET "/capture/cost?event=$A2" | j '"cost while held: " + d["text"]'
c POST /capture/release >/dev/null
D=$(c POST /capture/finish)
SAVED=$(echo "$D" | j 'd["selected"]["a_second"]')
echo "$D" | j '"saved: " + d["path"] + "\ntotals: %s" % d["summary"]["totals"]'
[ "$SAVED" = "$A2" ] || fail "live event e$A2 is e$SAVED in the saved artifact"
echo "OK: live event e$A2 (A's second attempt) is the same id in the saved artifact"
