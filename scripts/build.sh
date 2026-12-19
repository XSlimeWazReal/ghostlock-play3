#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Build the two Play3 payload artifacts (the embedded su daemon is built
# as a dependency of the preload .so).
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT_DIR"
NDK_ROOT=${NDK_ROOT:-/opt/android-ndk}
API=${API:-35}
command -v make >/dev/null 2>&1 || { echo "error: make not found" >&2; exit 1; }
[ -d "$NDK_ROOT" ] || { echo "error: Android NDK not found at $NDK_ROOT; set NDK_ROOT=/path/to/ndk" >&2; exit 1; }
echo "[build] NDK_ROOT=$NDK_ROOT API=$API"
make NDK_ROOT="$NDK_ROOT" API="$API" play3
ls -l build/ionstack_preload.so build/ionstack_perf_target build/su_daemon_aarch64_pie
echo "[build] done"
