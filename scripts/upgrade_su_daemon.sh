#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
# Thin wrapper: hot-upgrade the ionx-core su daemon without touching runtime root
# (delegates daemon binary restart to ionx-core's upgrade_su_daemon.sh).
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SUB="$ROOT_DIR/vendor/ionx-core/scripts/upgrade_su_daemon.sh"
[ -f "$SUB" ] || { echo "error: missing $SUB (run: git submodule update --init vendor/ionx-core)" >&2; exit 1; }

NEW_SRC="${SU_BIN:-}"
if [ -z "$NEW_SRC" ]; then
  if [ -x "$ROOT_DIR/build/su_daemon_aarch64_pie" ]; then
    NEW_SRC="$ROOT_DIR/build/su_daemon_aarch64_pie"
  else
    NEW_SRC="$ROOT_DIR/prebuilt/ionx"
  fi
fi
[ -x "$NEW_SRC" ] || { echo "error: missing new daemon binary $NEW_SRC (run scripts/build.sh first)" >&2; exit 1; }

STAGE_BIN=/data/local/tmp/ionx.new
STAGE_SH=/data/local/tmp/upgrade_su_core.sh
TARGET=/data/local/tmp/.ionx
SOCK=/data/local/tmp/.ionxsock

run_root() {
  local cmd=$1 out client
  for client in "$HOME/ionx" /data/local/tmp/.ionx; do
    if [ -x "$client" ] && out=$("$client" --status -c "$cmd" 2>&1); then
      printf '%s\n' "$out"
      return 0
    fi
  done
  if command -v adb >/dev/null 2>&1; then
    local target=${ADB_TARGET:-localhost:5555}
    adb connect "$target" >/dev/null 2>&1 || true
    if out=$(adb -s "$target" shell "/data/local/tmp/.ionx --status -c \"$cmd\"" 2>&1); then
      printf '%s\n' "$out"
      return 0
    fi
  fi
  return 1
}

id_out=$(run_root "id" || true)
case "$id_out" in
  *"uid=0(root)"*) ;;
  *) echo "error: current root daemon is not reachable (output: $id_out)" >&2; exit 1 ;;
esac

stage_cmd="cp '$NEW_SRC' '$STAGE_BIN' && chmod 755 '$STAGE_BIN' && cp '$SUB' '$STAGE_SH' && chmod 755 '$STAGE_SH'"
out=$(run_root "$stage_cmd && echo STAGE_OK" || true)
case "$out" in
  *STAGE_OK*) ;;
  *) echo "error: failed to stage binary/script in /data/local/tmp: $out" >&2; exit 1 ;;
esac

up_out=$(run_root "sh '$STAGE_SH' --new '$STAGE_BIN' --target '$TARGET' --socket '$SOCK'" || true)
printf '%s\n' "$up_out"
case "$up_out" in
  *SU_UPGRADE_OK*) ;;
  *) echo "error: upgrade did not report SU_UPGRADE_OK" >&2; exit 1 ;;
esac

# Refresh ~/ionx client to the updated client binary (atomic rename).
tmp="$HOME/ionx.new.$$"
refresh_cmd="cp '$TARGET' '$tmp' && chown $(id -u):$(id -g) '$tmp' && chmod 755 '$tmp' && mv -f '$tmp' '$HOME/ionx'"
run_root "$refresh_cmd" >/dev/null || true
rm -f "$STAGE_SH" 2>/dev/null || true

echo "[upgrade] su daemon/client (ionx-core) upgraded; runtime root payload untouched"
echo "[upgrade] now run: scripts/setup_termux_sudo.sh"
