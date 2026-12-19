#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Make Termux's normal `su` command use the ionx-su shim.
# The stock Termux su is only a wrapper that searches fixed system paths
# (/system/bin/su, /su/bin/su, ...), so it cannot find the ionx daemon.
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HOME_DIR=${HOME:?}
SHIM="$HOME_DIR/.local/bin/ionx-su"
IONX="$HOME_DIR/ionx"
PREFIX_DIR=${PREFIX:-/data/data/com.termux/files/usr}
SU_BIN="$PREFIX_DIR/bin/su"

[ -x "$ROOT_DIR/scripts/ionx-su" ] || { echo "error: missing $ROOT_DIR/scripts/ionx-su" >&2; exit 1; }
mkdir -p "$(dirname "$SHIM")"
if command -v install >/dev/null 2>&1; then
  install -m 700 "$ROOT_DIR/scripts/ionx-su" "$SHIM"
else
  cp "$ROOT_DIR/scripts/ionx-su" "$SHIM"
  chmod 700 "$SHIM"
fi

if [ ! -x "$IONX" ]; then
  echo "error: $IONX missing; run scripts/setup_termux_sudo.sh after root first" >&2
  exit 1
fi
ver=$("$IONX" --version 2>/dev/null || true)
if [ "$ver" != "ionx-pty" ]; then
  echo "error: ~/ionx is not the PTY client; run scripts/setup_termux_sudo.sh / upgrade first" >&2
  exit 1
fi
if ! "$IONX" --status -c "id" 2>/dev/null | grep -q 'uid=0(root)'; then
  echo "error: root daemon is not reachable" >&2
  exit 1
fi

if [ -e "$SU_BIN" ] && [ ! -L "$SU_BIN" ]; then
  if ! grep -q 'ionx-su' "$SU_BIN" 2>/dev/null; then
    cp -p "$SU_BIN" "$SU_BIN.termux-backup"
  fi
fi
ln -sf "$SHIM" "$SU_BIN"

echo "[setup] $SU_BIN -> $SHIM"
echo "[setup] test: su -c id ; su"
