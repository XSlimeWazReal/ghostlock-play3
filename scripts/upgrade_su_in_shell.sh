#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Run as root on the device.  Atomically replaces /data/local/tmp/.ionx with
# /data/local/tmp/ionx.new and restarts only the root su daemon listener.
# The exploit payload holder (ll_root_child) is never touched.
set -u

NEW=/data/local/tmp/ionx.new
TARGET=/data/local/tmp/.ionx

if [ ! -f "$NEW" ]; then
  echo "UPGRADE_FAIL missing $NEW" >&2
  exit 1
fi

# Find root ionx processes that are daemon listeners:
#   comm == ionx, uid 0, cmdline contains --daemon, and their parent is not
#   another ionx (per-connection children have an ionx parent).
listeners=""
for p in /proc/[0-9]*; do
  c=$(cat "$p/comm" 2>/dev/null) || continue
  [ "$c" = "ionx" ] || continue
  uid=$(awk '/^Uid:/ {print $2}' "$p/status" 2>/dev/null)
  [ "$uid" = "0" ] || continue
  cmd=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
  case "$cmd" in
    *--daemon*) ;;
    *) continue ;;
  esac
  pp=$(awk '/^PPid:/ {print $2}' "$p/status" 2>/dev/null)
  [ -n "$pp" ] || continue
  pc=$(cat "/proc/$pp/comm" 2>/dev/null) || pc=""
  [ "$pc" = "ionx" ] && continue
  listeners="$listeners ${p#/proc/}"
done

mv -f "$NEW" "$TARGET" || { echo "UPGRADE_FAIL mv" >&2; exit 1; }
chmod 755 "$TARGET" || { echo "UPGRADE_FAIL chmod" >&2; exit 1; }

for pid in $listeners; do
  kill "$pid" 2>/dev/null || true
done
sleep 1

"$TARGET" --daemonize || { echo "UPGRADE_FAIL start" >&2; exit 1; }
sleep 1
echo "SU_UPGRADE_OK listeners=${listeners:-none}"
