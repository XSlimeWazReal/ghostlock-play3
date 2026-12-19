#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Termux-only runner.  It does NOT run the exploit as the Termux app uid:
# it uses the local adb shell (uid 2000, usually over TCP localhost:5555) to
# push and execute the payload in the shell context, and streams progress.
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BUILD_DIR="$ROOT_DIR/build"
source "$ROOT_DIR/scripts/lib.sh"
FORCE=0
DRY_RUN=0
MODE=default

usage() {
  cat <<'EOF'
Usage: scripts/run_termux.sh [--force] [--dry-run] [--fast]

Env:
  ADB_TARGET  existing adb device target (default: try localhost:5555)
  ADB         adb binary (default: adb; install with: pkg install android-tools)

Prerequisite: a local adbd over TCP and an authorized adb key.
  From a USB host: adb tcpip 5555   (once per boot; USB required)
  Or while rooted: setprop persist.adb.tcp.port 5555 (persists for future boots)
  Then in Termux:  adb connect localhost:5555
  and approve the on-device debugging authorization dialog.
--fast halves only the fresh-set validation scan (speed/reliability tradeoff).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --fast) MODE=fast ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

ADB_BIN=${ADB:-adb}
command -v "$ADB_BIN" >/dev/null 2>&1 || die "adb not found; run: pkg install android-tools"

target=${ADB_TARGET:-}
if [ -z "$target" ]; then
  "$ADB_BIN" connect localhost:5555 >/dev/null 2>&1 || true
  mapfile -t devices < <("$ADB_BIN" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')
  case "${#devices[@]}" in
    0)
      echo "adb devices:" >&2
      "$ADB_BIN" devices >&2 2>&1 || true
      die "no usable local adb device. Enable TCP adb (adb tcpip 5555 from USB, or persist.adb.tcp.port=5555), connect 'adb connect localhost:5555', and approve the debugging authorization dialog."
      ;;
    1) target=${devices[0]} ;;
    *)
      if printf '%s\n' "${devices[@]}" | grep -qx 'localhost:5555'; then
        target=localhost:5555
      else
        die "multiple adb devices: ${devices[*]} (set ADB_TARGET=localhost:5555)"
      fi
      ;;
  esac
fi
case "$target" in
  *:*) "$ADB_BIN" connect "$target" >/dev/null 2>&1 || true ;;
esac
state=$("$ADB_BIN" -s "$target" get-state 2>/dev/null || true)
if [ "$state" != device ]; then
  echo "adb devices:" >&2
  "$ADB_BIN" devices >&2 2>&1 || true
  die "device target $target is not in 'device' state (unauthorized/offline?). Approve the debugging dialog for this adb key, then retry."
fi
ADB_CMD=("$ADB_BIN" -s "$target")
echo "[termux] local adb target=$target"

guard_device

if [ ! -f "$BUILD_DIR/ionstack_preload.so" ] || [ ! -f "$BUILD_DIR/ionstack_perf_target" ]; then
  die "missing build/ artifacts. Build on the host with scripts/build.sh and copy the project (including build/) to Termux."
fi
if [ "$DRY_RUN" = 1 ]; then
  echo "[dry-run] would push the payload and run it through the local adb shell (uid 2000, mode=$MODE)"
  exit 0
fi

push_payload "$BUILD_DIR"
run_and_check_root termux "$MODE"
echo "Termux client: ~/ionx (if copied) or: adb -s $target shell /data/local/tmp/.ionx"
echo "sudo/htop: run scripts/setup_termux_sudo.sh after root (see README)"
