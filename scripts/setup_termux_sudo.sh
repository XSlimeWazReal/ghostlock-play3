#!/data/data/com.termux/files/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 yoyicue
#
# Run inside Termux after a successful root (ionx daemon running).
#
# 1. Replace ~/ionx with the client installed by the new exploit
#    (/data/local/tmp/.ionx), which supports -t (PTY) and --status.
# 2. Install the ionx-su shim into ~/.local/bin/ionx-su.
# 3. Configure termux-sudo (~/.config/sudo/sudo.config) to use it.
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HOME_DIR=${HOME:?}
IONX="$HOME_DIR/ionx"
SHIM="$HOME_DIR/.local/bin/ionx-su"
CONF_DIR="$HOME_DIR/.config/sudo"
CONF="$CONF_DIR/sudo.config"

if [ ! -x "$ROOT_DIR/scripts/ionx-su" ]; then
  echo "error: missing $ROOT_DIR/scripts/ionx-su" >&2
  exit 1
fi
if ! command -v sudo >/dev/null 2>&1; then
  echo "warning: termux sudo package not found; install it with: pkg install sudo" >&2
fi

update_client() {
  local cmd tmp new_ver
  # Replace by rename: the currently running ~/ionx client is executing the
  # old inode, and overwriting it in place would hit ETXTBSY.
  tmp="$IONX.new.$$"
  cmd="cp /data/local/tmp/.ionx '$tmp' && chown $(id -u):$(id -g) '$tmp' && chmod 755 '$tmp' && mv -f '$tmp' '$IONX'"
  # Preferred: the freshly installed client under /data/local/tmp (the
  # permissive map is active after root).  Fall back to the old client.
  if [ -x /data/local/tmp/.ionx ]; then
    if command -v timeout >/dev/null 2>&1; then
      new_ver=$(timeout 2 /data/local/tmp/.ionx --version </dev/null 2>/dev/null || true)
    else
      new_ver=$(/data/local/tmp/.ionx --version </dev/null 2>/dev/null || true)
    fi
    if [[ "$new_ver" == *ionx-pty* ]]; then
      /data/local/tmp/.ionx --status -c "$cmd"
      return $?
    fi
  fi
  if [ -x "$IONX" ] && "$IONX" -c "id" >/dev/null 2>&1; then
    "$IONX" -c "$cmd"
    if command -v timeout >/dev/null 2>&1; then
      new_ver=$(timeout 2 "$IONX" --version </dev/null 2>/dev/null || true)
    else
      new_ver=$("$IONX" --version </dev/null 2>/dev/null || true)
    fi
    [[ "$new_ver" == *ionx-pty* ]]
    return $?
  fi
  if command -v adb >/dev/null 2>&1; then
    local target=${ADB_TARGET:-localhost:5555}
    adb connect "$target" >/dev/null 2>&1 || true
    if adb -s "$target" get-state 2>/dev/null | grep -qx device; then
      adb -s "$target" shell "/data/local/tmp/.ionx --status -c \"$cmd\"" || return 1
      if command -v timeout >/dev/null 2>&1; then
        new_ver=$(timeout 2 "$IONX" --version </dev/null 2>/dev/null || true)
      else
        new_ver=$("$IONX" --version </dev/null 2>/dev/null || true)
      fi
      [[ "$new_ver" == *ionx-pty* ]]
      return $?
    fi
  fi
  return 1
}

if ! update_client; then
  echo "error: root daemon not reachable; run the exploit first (default mode), then rerun this script" >&2
  exit 1
fi
if [ ! -x "$IONX" ]; then
  echo "error: failed to install $IONX" >&2
  exit 1
fi

mkdir -p "$HOME_DIR/.local/bin" "$CONF_DIR"
if command -v install >/dev/null 2>&1; then
  install -m 700 "$ROOT_DIR/scripts/ionx-su" "$SHIM"
else
  cp "$ROOT_DIR/scripts/ionx-su" "$SHIM"
  chmod 700 "$SHIM"
fi

if [ -f "$CONF" ]; then
  cp -p "$CONF" "$CONF.bak.$(date +%s)"
  if grep -q 'SUDO__SU_PATH' "$CONF"; then
    echo "warning: $CONF already sets SUDO__SU_PATH; ensure it points to $SHIM" >&2
  else
    {
      echo ""
      echo "# ionx-su integration (added by ghostlock-play3)"
      printf 'SUDO__SU_PATH="%s"\n' "$SHIM"
      echo 'SUDO__SU_SKIP_OPTIONS_CHECK=1'
    } >> "$CONF"
  fi
else
  {
    printf 'SUDO__SU_PATH="%s"\n' "$SHIM"
    echo 'SUDO__SU_SKIP_OPTIONS_CHECK=1'
  } > "$CONF"
fi

echo "[setup] client: $IONX"
echo "[setup] shim:   $SHIM"
echo "[setup] config: $CONF"
echo "[setup] test: sudo id ; sudo htop"
