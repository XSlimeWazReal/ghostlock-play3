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
SWAP_SIZE_MB=${SWAP_SIZE_MB:-2048}
LOCK=/data/local/tmp/ionx-swap.lock

if [ "$(id -u)" != 0 ]; then
  echo "setup_swap: must run as root" >&2
  exit 1
fi

# Serialize concurrent setup attempts (watcher retries, manual runs, etc.).
exec 9>"$LOCK" || { echo "setup_swap: cannot open $LOCK" >&2; exit 1; }
if ! flock -w 10 9; then
  echo "setup_swap: another setup is still running" >&2
  exit 1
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
  dd if=/dev/zero of="$SWAPFILE" bs=1M count="$SWAP_SIZE_MB" || exit 1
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
