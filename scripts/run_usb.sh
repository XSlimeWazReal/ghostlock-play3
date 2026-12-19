#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Host-side USB runner: push the Play3 payload and stream root progress.
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BUILD_DIR="$ROOT_DIR/build"
source "$ROOT_DIR/scripts/lib.sh"
DO_BUILD=0
FORCE=0
DRY_RUN=0
MODE=default

usage() {
  cat <<'EOF'
Usage: scripts/run_usb.sh [--build] [--force] [--dry-run] [--fast]

Env:
  ANDROID_SERIAL  required when more than one adb device is connected
  ADB             adb binary (default: adb)

Requires a clean boot: the script refuses if ll_root_child/ionx is already
running.  Use --build to rebuild the payload first.
--fast halves only the fresh-set validation scan (speed/reliability tradeoff).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --build) DO_BUILD=1 ;;
    --force) FORCE=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --fast) MODE=fast ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

ADB_BIN=${ADB:-adb}
command -v "$ADB_BIN" >/dev/null 2>&1 || die "adb not found (set ADB=/path/to/adb)"

mapfile -t devices < <("$ADB_BIN" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')
serial=${ANDROID_SERIAL:-}
if [ -z "$serial" ]; then
  case "${#devices[@]}" in
    0) die "no adb device in 'device' state (connect USB, enable USB debugging, authorize this host)" ;;
    1) serial=${devices[0]} ;;
    *) die "multiple adb devices: ${devices[*]} (set ANDROID_SERIAL=...)" ;;
  esac
fi
ADB_CMD=("$ADB_BIN" -s "$serial")
"${ADB_CMD[@]}" get-state >/dev/null 2>&1 || die "device $serial is not ready (unauthorized/offline?)"
echo "[host] adb serial=$serial"

guard_device

if [ "$DO_BUILD" = 1 ] || [ ! -f "$BUILD_DIR/ionstack_preload.so" ] || [ ! -f "$BUILD_DIR/ionstack_perf_target" ]; then
  "$ROOT_DIR/scripts/build.sh"
fi
if [ "$DRY_RUN" = 1 ]; then
  echo "[dry-run] would push build/ionstack_preload.so, build/ionstack_perf_target and scripts/run_in_shell.sh"
  echo "[dry-run] would run: adb -s $serial shell 'sh /data/local/tmp/run_in_shell.sh $MODE'"
  exit 0
fi

push_payload "$BUILD_DIR"
run_and_check_root usb "$MODE"
