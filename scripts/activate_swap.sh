#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Thin wrapper: swap watcher script is maintained in ionx-core (scripts/extras/).
set -u
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
SUB="$SCRIPT_DIR/../vendor/ionx-core/scripts/extras/activate_swap.sh"
if [ ! -f "$SUB" ]; then
  echo "activate_swap: missing $SUB (run: git submodule update --init vendor/ionx-core)" >&2
  exit 1
fi
exec bash "$SUB" "$@"
