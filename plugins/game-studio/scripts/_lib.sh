# shared helpers for game-studio shell scripts (sourced, not run)
set -u
TK="${GS_TOOLKIT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
gstate() { python3 "$TK/scripts/gstate.py" "$@"; }
GS=gstate   # `$GS get phase` calls the function: as text, a toolkit path with spaces would fall apart
GODOT_BIN="${GODOT:-$(command -v godot 2>/dev/null || true)}"
if [ -z "$GODOT_BIN" ] && [ -x /Applications/Godot.app/Contents/MacOS/Godot ]; then
  GODOT_BIN=/Applications/Godot.app/Contents/MacOS/Godot
fi
need_godot() { [ -n "$GODOT_BIN" ] || { echo "godot not found: brew install --cask godot (or export GODOT=/path)" >&2; exit 2; }; }
proj_root() {
  local d="$PWD"
  while [ "$d" != "/" ]; do [ -f "$d/.game/state.json" ] && { echo "$d"; return; }; d="$(dirname "$d")"; done
  echo "not inside a game-studio project" >&2; exit 1
}
# print only error-ish lines (deduped, capped) from a log file
errors_of() { grep -E "SCRIPT ERROR|^ERROR|ERROR:|Parse Error|Failed to|error:|FAILED" "$1" | sed 's/^[[:space:]]*//' | sort | uniq -c | sort -rn | head -"${2:-20}"; }
# Apple sign-in saved by `gs run apple_auth` (plain KEY=VALUE, never executed); variables already in the environment win
_AE="${GAME_STUDIO_HOME:-$HOME/.game-studio}/apple.env"
if [ -f "$_AE" ]; then while IFS='=' read -r _k _v; do case "$_k" in ASC_KEY_ID|ASC_ISSUER_ID|ASC_KEY_PATH|APPLE_TEAM_ID) [ -n "${!_k:-}" ] || export "$_k=$_v";; esac; done <"$_AE"; fi
need_env() { local m=""; for v in "$@"; do [ -n "${!v:-}" ] || m="$m $v"; done; [ -z "$m" ] || { echo "missing env:$m" >&2; exit 3; }; }
