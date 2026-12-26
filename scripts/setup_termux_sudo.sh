#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
# Thin wrapper: refresh ~/ionx from ghostlock's staged client if available, then
# delegate termux-sudo configuration to ionx-core (vendor/ionx-core).
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SUB="$ROOT_DIR/vendor/ionx-core/scripts/setup_termux_sudo.sh"
if [ ! -f "$SUB" ]; then
  echo "error: missing $SUB (run: git submodule update --init vendor/ionx-core)" >&2
  exit 1
fi

if [ -z "${IONX:-}" ] && [ -z "${SKIP_IONX_UPDATE:-}" ] && [ -x /data/local/tmp/.ionx ]; then
  HOME_DIR=${HOME:?}
  IONX_BIN="$HOME_DIR/ionx"
  tmp="$IONX_BIN.new.$$"
  cp_cmd="cp /data/local/tmp/.ionx '$tmp' && chown $(id -u):$(id -g) '$tmp' && chmod 755 '$tmp' && mv -f '$tmp' '$IONX_BIN'"
  for launcher in /data/local/tmp/.ionx "$IONX_BIN"; do
    if [ -x "$launcher" ] && "$launcher" --status -c "$cp_cmd" >/dev/null 2>&1; then
      echo "[setup] updated $IONX_BIN from /data/local/tmp/.ionx"
      break
    fi
  done
fi

if [ -z "${IONX:-}" ] && [ -x "$HOME/ionx" ]; then
  export IONX="$HOME/ionx"
fi
exec bash "$SUB" "$@"
