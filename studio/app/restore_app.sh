#!/bin/bash
# Put a saved Azarga.app (and optionally code and data) back when the app itself is broken. Usage: restore_app.sh [list | NAME|latest|previous [--code] [--data]]
# Needs only bash, git and macOS tools. A copy is kept at ~/.game-studio/backups/restore_app.sh by build_app.sh --install.
set -euo pipefail
GS_HOME="${GAME_STUDIO_HOME:-$HOME/.game-studio}"; B="$GS_HOME/backups"
# The app was called Game Studio until December 2026. A download can also stand in /Applications.
DEST="$HOME/Applications/Azarga.app"; if [ ! -d "$DEST" ] && [ -d "/Applications/Azarga.app" ] && [ -w /Applications ]; then DEST="/Applications/Azarga.app"; fi
copy() { for n in "Azarga.app" "Game Studio.app"; do if [ -d "$B/$1/$n" ]; then echo "$B/$1/$n"; return; fi; done; }      # the app in a restore point
meta() { plutil -extract "$2" raw -o - "$B/$1/meta.json" 2>/dev/null || true; }
# The point has a complete copy of this part (app or data). The previous app has no meta.json; its data was copied before the install went on.
holds() {
  if [ "$1" = previous-app ]; then [ "$2" = app ] || [ -f "$B/$1/studio.db" ]; return; fi
  case "$(plutil -extract saved json -o - "$B/$1/meta.json" 2>/dev/null)" in *"\"$2\""*) return 0;; esac; return 1
}
points() { for d in "$B"/*/; do n="$(basename "$d")"; if [ -f "$B/$n/meta.json" ]; then echo "$n"; fi; done 2>/dev/null | sort -r; }
if [ "${1:-list}" = "list" ]; then
  [ -n "$(copy previous-app)" ] && echo "previous   the app replaced by the last install$(holds previous-app data && printf ', with its data')"
  for n in $(points); do echo "$n   $(meta "$n" note)$(holds "$n" app || printf ' (no app copy)')"; done
  echo "OK: restore with: $0 NAME|latest|previous [--code] [--data]"; exit 0
fi
NAME="$1"; shift; CODE=0; DATA=0
for a in "$@"; do case "$a" in --code) CODE=1;; --data) DATA=1;; *) echo "FAIL: unknown option $a"; exit 1;; esac; done
[ "$NAME" = "latest" ] && NAME="$(for n in $(points); do holds "$n" app && { echo "$n"; break; }; done; true)"
[ "$NAME" = "previous" ] && NAME="previous-app"
SRC="$B/$NAME"
[ -n "$NAME" ] && [ -d "$SRC" ] || { echo "FAIL: no restore point '$NAME' in $B ($0 list)"; exit 1; }
if [ "$DATA" = 1 ]; then
  holds "$NAME" data && [ -f "$SRC/studio.db" ] || { echo "FAIL: '$NAME' has no studio data; nothing was restored"; exit 1; }
  if pgrep -x StudioApp >/dev/null; then echo "FAIL: quit Azarga before restoring data"; exit 1; fi
  # The phone service and a running drain outlive the app, and copying over a database they have open corrupts it.
  OPEN="$(/usr/sbin/lsof -t -- "$GS_HOME/studio/studio.db" 2>/dev/null | tr '\n' ' ' || true)"
  if [ -n "$OPEN" ]; then echo "FAIL: studio.db is open in process ${OPEN% }; run studio phone stop, or let the current run end, first"; exit 1; fi
  # Access does not come back with the data: a remote app signed out since the point was saved, or a phone unpaired since, stays out.
  # The current database may be the broken part, so nobody's access is copied from it. Leases go too, because no work is running.
  # A journal left by a recovery that was cut off would be applied to the new copy, so it goes first.
  NEW="$GS_HOME/studio/studio.db.restoring"; drop_new() { rm -f "$NEW" "$NEW-journal" "$NEW-wal" "$NEW-shm"; }
  drop_new; trap drop_new EXIT; mkdir -p "$GS_HOME/studio"
  { cp "$SRC/studio.db" "$NEW" && /usr/bin/sqlite3 "$NEW" "BEGIN; DELETE FROM leases; DELETE FROM kv WHERE key='remote';
    UPDATE kv SET value=json_remove(value,'\$.user_id','\$.chat_id','\$.username','\$.session','\$.pair') WHERE key='chat.telegram'; COMMIT"; } \
    || { echo "FAIL: could not prepare the saved studio.db (is the disk full?); nothing was restored"; exit 1; }
fi
STAMP="$(date +%Y%m%d-%H%M%S)"
if [ -n "$(copy "$NAME")" ] && holds "$NAME" app; then
  mkdir -p "$(dirname "$DEST")"
  # The app being replaced is kept, so this can be undone by hand.
  if [ -d "$DEST" ]; then rm -rf "$B/replaced-app"; mkdir -p "$B/replaced-app"; mv "$DEST" "$B/replaced-app/"; fi
  ditto "$(copy "$NAME")" "$DEST"
  LINK="$HOME/Applications/Game Studio.app"; if [ -L "$LINK" ]; then ln -sfn "$DEST" "$LINK"; fi
  echo "app: restored (the one it replaced is in $B/replaced-app); quit and reopen it"
else
  echo "app: $NAME has no app copy; nothing changed"
fi
if [ "$CODE" = 1 ]; then
  REPO="$(meta "$NAME" repo)"; COMMIT="$(meta "$NAME" commit)"; BRANCH="$(meta "$NAME" branch)"; HEAD0="$(meta "$NAME" head)"
  [ -n "$REPO" ] && [ -n "$COMMIT" ] || { echo "FAIL: $NAME has no code snapshot"; exit 1; }
  # Git refuses to reset an edited file that it was told to leave alone (h: assume-unchanged, S: skip-worktree), so it minds them for now.
  # However this ends, they are left alone again: such an edit is often a password, and must not end up in the next commit.
  # One that is not there was removed on purpose or is outside a sparse checkout. Git marks nothing if it is given a file that it does not track.
  export LC_ALL=C                                                                    # file names are bytes to tr, sed and grep
  files() { git -C "$REPO" ls-files -z "$@" | tr '\0' '\n'; }
  marked() { files -v | sed -n "s/^$1 //p" | while IFS= read -r f; do if [ -e "$REPO/$f" ]; then printf '%s\n' "$f"; fi; done; }
  mark() { if [ -n "$2" ]; then files | { grep -Fx -e "$2" || true; } | tr '\n' '\0' | git -C "$REPO" update-index "$1" -z --stdin; fi; }
  ALONE="$(marked '[hs]')"; SKIPPED="$(marked '[Ss]')"
  trap 'mark --assume-unchanged "$ALONE" || true; mark --skip-worktree "$SKIPPED" || true; [ "$DATA" = 0 ] || drop_new' EXIT
  mark --no-assume-unchanged "$ALONE"; mark --no-skip-worktree "$SKIPPED"
  # Current work is kept first, uncommitted and untracked files included. Tags get pushed, so with such files it is not a tag.
  KEPT="refs/tags/restore/manual-$STAMP"; [ -z "$ALONE$SKIPPED" ] || KEPT="refs/studio-restore/manual-$STAMP"
  if [ -n "$(git -C "$REPO" status --porcelain)" ]; then
    git -C "$REPO" stash push -q -u -m "before manual restore $STAMP"; git -C "$REPO" update-ref "$KEPT" 'stash@{0}'; git -C "$REPO" stash drop -q
  else git -C "$REPO" update-ref "$KEPT" HEAD; fi
  [ -n "$BRANCH" ] && git -C "$REPO" checkout -q "$BRANCH"
  git -C "$REPO" reset -q --hard "$COMMIT"
  [ -n "$HEAD0" ] && git -C "$REPO" reset -q --mixed HEAD~1
  for flag in assume-unchanged skip-worktree; do mark "--$flag" "$(meta "$NAME" "left_alone.$flag")"; done                  # also what is not tracked now
  echo "code: $REPO is back at $NAME (what was there is kept as $KEPT)"
fi
if [ "$DATA" = 1 ]; then
  for f in studio.db config.json; do
    [ -f "$SRC/$f" ] || continue
    [ -f "$GS_HOME/studio/$f" ] && cp "$GS_HOME/studio/$f" "$GS_HOME/studio/$f.before-restore-$STAMP"
    if [ "$f" = studio.db ]; then
      # After a crash the newest rows are only in the WAL. Beside the kept copy, under its name, SQLite still reads them.
      if [ -f "$GS_HOME/studio/studio.db-wal" ]; then mv "$GS_HOME/studio/studio.db-wal" "$GS_HOME/studio/studio.db.before-restore-$STAMP-wal"; fi
      rm -f "$GS_HOME/studio/studio.db-shm"
      mv "$NEW" "$GS_HOME/studio/studio.db"
    else cp "$SRC/$f" "$GS_HOME/studio/$f"; fi
  done
  echo "data: studio.db and config.json restored (old ones kept as *.before-restore-$STAMP); sign in remote apps and pair the phone again"
fi
echo "OK: restored $NAME"
