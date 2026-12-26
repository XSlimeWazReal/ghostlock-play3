#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Thin wrapper: swap setup script is maintained in ionx-core (scripts/extras/).
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SUB="$SCRIPT_DIR/../vendor/ionx-core/scripts/extras/setup_swap.sh"
if [ ! -f "$SUB" ]; then
  echo "setup_swap: missing $SUB (run: git submodule update --init vendor/ionx-core)" >&2
  exit 1
fi
exec /system/bin/sh "$SUB" "$@"
