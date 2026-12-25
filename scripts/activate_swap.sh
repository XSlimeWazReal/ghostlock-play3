#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Termux-side watcher for the runtime-root ionx daemon. Intended to be a
# tmux service: it waits until the exploit root exists, runs the root-side
# setup_swap.sh, then stays alive and rechecks the swap state.
set -u
set -o pipefail

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
IONX=${IONX:-$HOME/ionx}
ROOT_SCRIPT="$ROOT_DIR/scripts/setup_swap.sh"
LOG="$HOME/swap-activate.log"
LOCK="$HOME/.swap-activate.lock"

log() {
  printf '[%s] %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"
}

[ -r "$ROOT_SCRIPT" ] || { log "missing $ROOT_SCRIPT"; exit 1; }

# Only one watcher may poll/activate at a time.  A short wait lets a tmux
# restart or a concurrent manual invocation settle.
exec 8>"$LOCK" || { log "cannot open $LOCK"; exit 1; }
if ! flock -w 5 8; then
  log "another activate_swap.sh is already running; exiting"
  exit 0
fi

log "waiting for ionx root daemon..."
active=0
failing=0
while true; do
  root=0
  if [ -x "$IONX" ]; then
    id_out=$(timeout 5 "$IONX" --status -c "id" 2>/dev/null || true)
    case "$id_out" in
      *"uid=0(root)"*) root=1 ;;
    esac
  fi

  if [ "$root" = 1 ]; then
    # Stream the root-side output (including dd progress) to both the
    # terminal and the log instead of capturing it silently.
    if timeout 600 "$IONX" --status -c "sh '$ROOT_SCRIPT'" 2>&1 | tee -a "$LOG"; then
      if [ "$active" = 0 ]; then
        log "traditional swap active"
      fi
      active=1
      failing=0
    else
      rc=${PIPESTATUS[0]}
      if [ "$active" = 1 ] || [ "$failing" = 0 ]; then
        log "swap setup failed (rc=$rc)"
        failing=1
      fi
      active=0
    fi
  else
    if [ "$active" = 1 ]; then
      log "root daemon unavailable; will retry"
      active=0
    fi
  fi

  sleep 30
done
