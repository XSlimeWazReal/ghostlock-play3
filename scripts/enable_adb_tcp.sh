#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# One-time setup while the runtime root is active: make adbd listen on TCP
# at boot for the Termux-only workflow.  Run from the host:
#   ANDROID_SERIAL=<serial> scripts/enable_adb_tcp.sh
set -euo pipefail

ADB_BIN=${ADB:-adb}
command -v "$ADB_BIN" >/dev/null 2>&1 || { echo "error: adb not found" >&2; exit 1; }

serial=${ANDROID_SERIAL:-}
if [ -z "$serial" ]; then
  mapfile -t devices < <("$ADB_BIN" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')
  case "${#devices[@]}" in
    0) echo "error: no adb device" >&2; exit 1 ;;
    1) serial=${devices[0]} ;;
    *) echo "error: multiple adb devices; set ANDROID_SERIAL" >&2; exit 1 ;;
  esac
fi
ADB_CMD=("$ADB_BIN" -s "$serial")

echo "[setup] setting persist.adb.tcp.port=5555 via the current root shell"
"${ADB_CMD[@]}" shell '/data/local/tmp/.ionx -c "setprop persist.adb.tcp.port 5555; getprop persist.adb.tcp.port"'

cat <<'EOF'
If this ROM honors persist.adb.tcp.port, adbd will listen on TCP 5555 after
the next boot.  In Termux: adb connect localhost:5555
Security: adb over TCP is exposed on the network; keep adb key authorization
and avoid untrusted networks.
EOF
