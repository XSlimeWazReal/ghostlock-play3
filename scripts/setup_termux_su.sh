#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
# Thin wrapper: configuration logic lives in ionx-core (vendor/ionx-core).
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SUB="$ROOT_DIR/vendor/ionx-core/scripts/setup_termux_su.sh"
if [ ! -f "$SUB" ]; then
  echo "error: missing $SUB (run: git submodule update --init vendor/ionx-core)" >&2
  exit 1
fi
exec bash "$SUB" "$@"
