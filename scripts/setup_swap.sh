#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Run as root. Idempotently enable a traditional swapfile alongside zram.
# If the file already has a swap signature it is reused as-is; no reformat.
# No -p is passed, so the kernel places it after the existing zram0.
set -u

PREFIX=/data/data/com.termux/files/usr
PATH="$PREFIX/bin:/system/bin:$PATH"
export PATH

SWAPFILE=${SWAPFILE:-/data/swapfile}
SWAP_SIZE_MB=${SWAP_SIZE_MB:-6144}
LOCK=/data/local/tmp/ionx-swap.lock

if [ "$(id -u)" != 0 ]; then
  echo "setup_swap: must run as root" >&2
  exit 1
fi

# Serialize concurrent setup attempts (watcher retries, manual runs, etc.).
# Do not rely on an inherited fd here: the ionx root daemon may close fds
# above 2, which made `flock 9` fail with "Bad file descriptor".  Instead,
# let flock open the lock path itself and re-exec this script under it.
if [ "${SETUP_SWAP_LOCKED:-0}" != "1" ]; then
  SETUP_SWAP_LOCKED=1 flock -w 10 -E 75 "$LOCK" sh "$0"
  rc=$?
  if [ "$rc" = 75 ]; then
    echo "setup_swap: another setup is still running" >&2
  fi
  exit "$rc"
fi

active=0
if swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$SWAPFILE"; then
  active=1
fi
loop=$(losetup -j "$SWAPFILE" 2>/dev/null | sed -n '1s/:.*//p')
if [ -n "$loop" ] && swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$loop"; then
  active=1
fi
if [ "$active" = 1 ]; then
  echo "setup_swap: $SWAPFILE is already active"
  swapon --show
  exit 0
fi

if [ ! -f "$SWAPFILE" ]; then
  echo "setup_swap: creating $SWAPFILE (${SWAP_SIZE_MB} MiB)"
  dd if=/dev/zero of="$SWAPFILE" bs=1M count="$SWAP_SIZE_MB" &
  dd_pid=$!
  while kill -0 "$dd_pid" 2>/dev/null; do
    if [ -f "$SWAPFILE" ]; then
      cur_bytes=$(ls -ln "$SWAPFILE" 2>/dev/null | awk '{print $5}')
      case "$cur_bytes" in
        ''|*[!0-9]*) ;;
        *)
          cur_mb=$((cur_bytes / 1048576))
          pct=$((cur_mb * 100 / SWAP_SIZE_MB))
          echo "setup_swap: ${cur_mb}/${SWAP_SIZE_MB} MiB (${pct}%)"
          ;;
      esac
    fi
    sleep 2
  done
  wait "$dd_pid" || exit 1
  echo "setup_swap: created $SWAPFILE (${SWAP_SIZE_MB} MiB)"
  chmod 600 "$SWAPFILE" || exit 1
fi

# 4K pages: SWAPSPACE2 is the last 10 bytes of the first page.
# Only format if the signature is missing; never reformat the user's file.
if [ "$(dd if="$SWAPFILE" bs=1 skip=4086 count=10 2>/dev/null)" != "SWAPSPACE2" ]; then
  echo "setup_swap: mkswap $SWAPFILE"
  mkswap "$SWAPFILE" || exit 1
fi

if swapon "$SWAPFILE"; then
  echo "setup_swap: direct swapfile enabled"
else
  # A concurrent/previous setup may have won the race.  Re-check before
  # falling back to a loop device, otherwise we could create a duplicate.
  if swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$SWAPFILE"; then
    echo "setup_swap: already active after race"
  else
    loop=$(losetup -j "$SWAPFILE" 2>/dev/null | sed -n '1s/:.*//p')
    if [ -n "$loop" ] && swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$loop"; then
      echo "setup_swap: loop swap already active"
    else
      echo "setup_swap: direct swapon failed; trying loop fallback"
      if [ -z "$loop" ]; then
        loop=$(losetup -f --show "$SWAPFILE") || { echo "setup_swap: losetup failed" >&2; exit 1; }
      fi
      # The backing file already has a swap signature (checked above); do
      # not mkswap the loop device, which could be in use.
      swapon "$loop" || { echo "setup_swap: loop swapon failed" >&2; exit 1; }
    fi
  fi
fi

swapon --show
free -h 2>/dev/null || true
