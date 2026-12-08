#!/bin/sh
# Pull-based deploy: run periodically by launchd (see
# com.twlinter-auto-deploy.plist.example). Builds and restarts the Discord bot
# only when origin/main moved; rolls back if the bot does not reconnect.
set -eu

SRC=$(cd "$(dirname "$0")/.." && pwd)        # git checkout to build from
DEPLOY_DIR=${DEPLOY_DIR:-$SRC}                # holds .env, binary, log
LABEL=${LABEL:-com.twlinter-discord}
BIN="$DEPLOY_DIR/twlinter-discord"
LOG="$DEPLOY_DIR/twlinter.log"
STAMP="$DEPLOY_DIR/.deployed-sha"

cd "$SRC"
git fetch -q origin main
target=$(git rev-parse origin/main)
[ "$(cat "$STAMP" 2>/dev/null)" = "$target" ] && exit 0

echo "$(date '+%F %T') deploying $target"
# ff-only: refuse to clobber local edits on the server instead of resetting.
git merge -q --ff-only origin/main
make -s src/engine/s2t_data.rs   # generated, gitignored
cargo build -q --release --features discord --bin twlinter-discord

backup="$BIN.bak-$(date +%Y%m%d%H%M%S)"
[ -f "$BIN" ] && cp -p "$BIN" "$backup"
cp target/release/twlinter-discord "$BIN.next"
mv "$BIN.next" "$BIN"

restart_and_check() {
  before=0
  [ -f "$LOG" ] && before=$(wc -l < "$LOG")
  launchctl kickstart -k "gui/$(id -u)/$LABEL"
  i=0
  while [ $i -lt 12 ]; do
    sleep 5
    tail -n +"$((before + 1))" "$LOG" 2>/dev/null | grep -q "Discord bot connected" && return 0
    i=$((i + 1))
  done
  return 1
}

if restart_and_check; then
  echo "$target" > "$STAMP"
  echo "$(date '+%F %T') deployed $target"
  # ponytail: keep the 3 newest backups; prune by name sort (timestamps).
  ls -1 "$BIN".bak-* 2>/dev/null | sort -r | tail -n +4 | while read -r f; do rm -f "$f"; done
else
  echo "$(date '+%F %T') $target did not connect within 60s; rolling back" >&2
  # Stamp anyway so a broken commit is not rebuilt every run; the next push retries.
  echo "$target" > "$STAMP"
  [ -f "$backup" ] && mv "$backup" "$BIN" && launchctl kickstart -k "gui/$(id -u)/$LABEL"
  exit 1
fi
