#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Hot-upgrade the su daemon/client while the old runtime root is still active.
# It does not reboot or rerun the exploit and never touches ll_root_child.
#
# Run in Termux:
#   scripts/upgrade_su_daemon.sh
# Then:
#   scripts/setup_termux_sudo.sh
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
NEW_SRC="$ROOT_DIR/prebuilt/ionx"
ROOT_SCRIPT="$ROOT_DIR/scripts/upgrade_su_in_shell.sh"
IONX="$HOME/ionx"
TARGET=${ADB_TARGET:-localhost:5555}

[ -x "$NEW_SRC" ] || { echo "error: missing executable $NEW_SRC" >&2; exit 1; }
[ -r "$ROOT_SCRIPT" ] || { echo "error: missing $ROOT_SCRIPT" >&2; exit 1; }

new_ver=$("$NEW_SRC" --version 2>/dev/null || true)
if [ "$new_ver" != "ionx-pty" ]; then
  echo "error: prebuilt/ionx is not the expected PTY build (version='$new_ver')" >&2
  exit 1
fi

adb_device() {
  if command -v adb >/dev/null 2>&1; then
    adb connect "$TARGET" >/dev/null 2>&1 || true
    if adb -s "$TARGET" get-state 2>/dev/null | grep -qx device; then
      return 0
    fi
  fi
  return 1
}

run_root() {
  local cmd=$1
  local out
  if [ -x "$IONX" ]; then
    if out=$("$IONX" -c "$cmd" 2>&1); then
      printf '%s\n' "$out"
      return 0
    fi
  fi
  if adb_device; then
    out=$(adb -s "$TARGET" shell "/data/local/tmp/.ionx -c \"$cmd\"" 2>&1) || return 1
    printf '%s\n' "$out"
    return 0
  fi
  return 1
}

root_id=$(run_root "id" || true)
case "$root_id" in
  *"uid=0(root)"*) ;;
  *) echo "error: current root daemon is not reachable (output: $root_id)" >&2; exit 1;;
esac

if adb_device; then
  adb -s "$TARGET" push "$NEW_SRC" /data/local/tmp/ionx.new >/dev/null
  adb -s "$TARGET" shell chmod 755 /data/local/tmp/ionx.new >/dev/null
else
  push_out=$(run_root "cp '$NEW_SRC' /data/local/tmp/ionx.new && chmod 755 /data/local/tmp/ionx.new && echo IONX_PUSH_OK" || true)
  case "$push_out" in
    *IONX_PUSH_OK*) ;;
    *) echo "error: failed to copy new binary into /data/local/tmp: $push_out" >&2; exit 1;;
  esac
fi

check_out=$(run_root "test -x /data/local/tmp/ionx.new && echo IONX_NEW_OK" || true)
case "$check_out" in
  *IONX_NEW_OK*) ;;
  *) echo "error: /data/local/tmp/ionx.new is missing" >&2; exit 1;;
esac

upgrade_out=$(run_root "sh '$ROOT_SCRIPT'" || true)
printf '%s\n' "$upgrade_out"
case "$upgrade_out" in
  *SU_UPGRADE_OK*) ;;
  *) echo "error: upgrade did not report SU_UPGRADE_OK" >&2; exit 1;;
esac

# The old client's C mode is still supported by the new daemon; this also
# avoids relying on the new client until setup_termux_sudo.sh updates ~/ionx.
for i in 1 2 3 4 5; do
  sleep 1
  id_out=$(run_root "id" || true)
  case "$id_out" in
    *"uid=0(root)"*) break;;
  esac
  if [ "$i" = 5 ]; then
    echo "error: new daemon not serving root after upgrade: $id_out" >&2
    exit 1
  fi
done

echo "[upgrade] su daemon/client upgraded; runtime root payload untouched"
echo "[upgrade] now run: scripts/setup_termux_sudo.sh"
