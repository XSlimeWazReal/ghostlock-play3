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

# The root command runs in a per-connection "ionx" child of the daemon
# listener.  Find that child through our own ancestry; its parent is the
# current listener.  This avoids parsing /proc/<pid>/cmdline (NUL handling
# differs in Android shells) and avoids matching unrelated root clients.
get_comm() {
  cat "/proc/$1/comm" 2>/dev/null
}
get_ppid() {
  awk '/^PPid:/ {print $2}' "/proc/$1/status" 2>/dev/null
}

listener=""
p=$$
while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null; do
  c=$(get_comm "$p")
  if [ "$c" = "ionx" ]; then
    pp=$(get_ppid "$p")
    if [ -n "$pp" ] && [ "$pp" -gt 1 ] 2>/dev/null; then
      pc=$(get_comm "$pp")
      [ "$pc" = "ionx" ] && listener=$pp
    fi
    break
  fi
  p=$(get_ppid "$p")
done

listeners=""
if [ -n "$listener" ]; then
  listeners="$listener"
else
  # Fallback for a root shell not spawned by the daemon: root ionx processes
  # with no ionx parent.
  for p in /proc/[0-9]*; do
    c=$(cat "$p/comm" 2>/dev/null) || continue
    [ "$c" = "ionx" ] || continue
    uid=$(awk '/^Uid:/ {print $2}' "$p/status" 2>/dev/null)
    [ "$uid" = "0" ] || continue
    pp=$(awk '/^PPid:/ {print $2}' "$p/status" 2>/dev/null)
    [ -n "$pp" ] || continue
    pc=$(cat "/proc/$pp/comm" 2>/dev/null) || pc=""
    [ "$pc" = "ionx" ] && continue
    listeners="$listeners ${p#/proc/}"
  done
fi

mv -f "$NEW" "$TARGET" || { echo "UPGRADE_FAIL mv" >&2; exit 1; }
chmod 755 "$TARGET" || { echo "UPGRADE_FAIL chmod" >&2; exit 1; }

for pid in $listeners; do
  kill "$pid" 2>/dev/null || true
done
sleep 1

"$TARGET" --daemonize || { echo "UPGRADE_FAIL start" >&2; exit 1; }
sleep 1
echo "SU_UPGRADE_OK listeners=${listeners:-none}"
