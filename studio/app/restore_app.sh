#!/bin/bash
# Put a saved Game Studio.app (and optionally code and data) back when the app itself is broken. Usage: restore_app.sh [list | NAME|latest|previous [--code] [--data]]
# Needs only bash, git and macOS tools. A copy is kept at ~/.game-studio/backups/restore_app.sh by build_app.sh --install.
set -euo pipefail
GS_HOME="${GAME_STUDIO_HOME:-$HOME/.game-studio}"; B="$GS_HOME/backups"; DEST="$HOME/Applications/Game Studio.app"
meta() { plutil -extract "$2" raw -o - "$B/$1/meta.json" 2>/dev/null || true; }
points() { for d in "$B"/*/; do n="$(basename "$d")"; if [ -f "$B/$n/meta.json" ]; then echo "$n"; fi; done 2>/dev/null | sort -r; }
if [ "${1:-list}" = "list" ]; then
  [ -d "$B/previous-app/Game Studio.app" ] && echo "previous   the app replaced by the last install"
  for n in $(points); do echo "$n   $(meta "$n" note)$([ -d "$B/$n/Game Studio.app" ] || printf ' (no app copy)')"; done
  echo "OK: restore with: $0 NAME|latest|previous [--code] [--data]"; exit 0
fi
NAME="$1"; shift; CODE=0; DATA=0
for a in "$@"; do case "$a" in --code) CODE=1;; --data) DATA=1;; *) echo "FAIL: unknown option $a"; exit 1;; esac; done
[ "$NAME" = "latest" ] && NAME="$(for n in $(points); do [ -d "$B/$n/Game Studio.app" ] && { echo "$n"; break; }; done)"
[ "$NAME" = "previous" ] && NAME="previous-app"
SRC="$B/$NAME"
[ -n "$NAME" ] && [ -d "$SRC" ] || { echo "FAIL: no restore point '$NAME' in $B ($0 list)"; exit 1; }
if [ "$DATA" = 1 ]; then
  [ -f "$SRC/studio.db" ] || { echo "FAIL: '$NAME' has no studio data; nothing was restored"; exit 1; }
  if pgrep -x StudioApp >/dev/null; then echo "FAIL: quit Game Studio before restoring data"; exit 1; fi
  # The phone service and a running drain outlive the app, and copying over a database they have open corrupts it.
  OPEN="$(/usr/sbin/lsof -t -- "$GS_HOME/studio/studio.db" 2>/dev/null | tr '\n' ' ' || true)"
  if [ -n "$OPEN" ]; then echo "FAIL: studio.db is open in process ${OPEN% }; run studio phone stop, or let the current run end, first"; exit 1; fi
fi
STAMP="$(date +%Y%m%d-%H%M%S)"
if [ -d "$SRC/Game Studio.app" ]; then
  mkdir -p "$HOME/Applications"
  # The app being replaced is kept, so this can be undone by hand.
  if [ -d "$DEST" ]; then rm -rf "$B/replaced-app"; mkdir -p "$B/replaced-app"; mv "$DEST" "$B/replaced-app/"; fi
  ditto "$SRC/Game Studio.app" "$DEST"
  echo "app: restored (the one it replaced is in $B/replaced-app); quit and reopen it"
else
  echo "app: $NAME has no app copy; nothing changed"
fi
if [ "$CODE" = 1 ]; then
  REPO="$(meta "$NAME" repo)"; COMMIT="$(meta "$NAME" commit)"; BRANCH="$(meta "$NAME" branch)"; HEAD0="$(meta "$NAME" head)"
  [ -n "$REPO" ] && [ -n "$COMMIT" ] || { echo "FAIL: $NAME has no code snapshot"; exit 1; }
  # Current work is kept under a tag first, uncommitted and untracked files included.
  if [ -n "$(git -C "$REPO" status --porcelain)" ]; then
    git -C "$REPO" stash push -q -u -m "before manual restore $STAMP"; git -C "$REPO" tag "restore/manual-$STAMP" 'stash@{0}'; git -C "$REPO" stash drop -q
  else git -C "$REPO" tag "restore/manual-$STAMP" HEAD; fi
  [ -n "$BRANCH" ] && git -C "$REPO" checkout -q "$BRANCH"
  git -C "$REPO" reset -q --hard "$COMMIT"
  [ -n "$HEAD0" ] && git -C "$REPO" reset -q --mixed HEAD~1
  echo "code: $REPO is back at $NAME (what was there is tagged restore/manual-$STAMP)"
fi
if [ "$DATA" = 1 ]; then
  for f in studio.db config.json; do
    [ -f "$SRC/$f" ] || continue
    [ -f "$GS_HOME/studio/$f" ] && cp "$GS_HOME/studio/$f" "$GS_HOME/studio/$f.before-restore-$STAMP"
    if [ "$f" = studio.db ]; then
      # After a crash the newest rows are only in the WAL. Beside the kept copy, under its name, SQLite still reads them.
      if [ -f "$GS_HOME/studio/studio.db-wal" ]; then mv "$GS_HOME/studio/studio.db-wal" "$GS_HOME/studio/studio.db.before-restore-$STAMP-wal"; fi
      rm -f "$GS_HOME/studio/studio.db-shm"
    fi
    cp "$SRC/$f" "$GS_HOME/studio/$f"
  done
  echo "data: studio.db and config.json restored (old ones kept as *.before-restore-$STAMP)"
fi
echo "OK: restored $NAME"
