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

if [ "$(id -u)" != 0 ]; then
  echo "setup_swap: must run as root" >&2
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
  echo "setup_swap: direct swapon failed; trying loop fallback"
  if [ -z "$loop" ]; then
    loop=$(losetup -f --show "$SWAPFILE") || { echo "setup_swap: losetup failed" >&2; exit 1; }
  fi
  if ! swapon "$loop"; then
    mkswap "$loop" || exit 1
    swapon "$loop" || { echo "setup_swap: loop swapon failed" >&2; exit 1; }
  fi
fi

swapon --show
free -h 2>/dev/null || true
