#!/usr/bin/env bash
# Auto-recover the phone's USB/adb interface without a physical replug.
#
# Detection: the USB device is still present (idVendor:idProduct matches) but
# `adb devices` no longer lists the expected serial.
# Reset:     toggle /sys/bus/usb/devices/<port>/authorized 0 -> 1 (preferred),
#            or fall back to `usbreset VVVV:PPPP` if /dev/bus/usb exists.
#
# Run this on the host (or any namespace where /sys is writable and the USB
# device is visible). Inside the DSH container /sys is read-only and
# /dev/bus/usb is absent, so the reset itself cannot be performed there.
#
# Usage:  ./usb_watchdog.sh <serial>   (or SERIAL=<serial> ./usb_watchdog.sh)
# Env:    VID, PID, INTERVAL, GRACE, MAX_ATTEMPTS

set -u

SERIAL="${1:-${SERIAL:-}}"
if [ -z "$SERIAL" ]; then
  echo "usage: $0 <serial> (or SERIAL=... $0)" >&2
  exit 2
fi
VID="${VID:-12d1}"
PID="${PID:-107e}"
INTERVAL="${INTERVAL:-3}"
GRACE="${GRACE:-20}"          # seconds USB-present+adb-absent before toggling
MAX_ATTEMPTS="${MAX_ATTEMPTS:-0}"  # 0 = infinite

adb_has_serial() {
  adb devices 2>/dev/null |
    awk -v s="$SERIAL" 'NR > 1 && $1 == s && $2 == "device" { found = 1 } END { exit !found }'
}

find_usb_device() {
  local d
  for d in /sys/bus/usb/devices/*; do
    [ -r "$d/idVendor" ] && [ -r "$d/idProduct" ] || continue
    [ "$(cat "$d/idVendor" 2>/dev/null)" = "$VID" ] || continue
    [ "$(cat "$d/idProduct" 2>/dev/null)" = "$PID" ] || continue
    printf '%s\n' "$d"
    return 0
  done
  return 1
}

reset_usb() {
  local dev="$1"
  if [ -w "$dev/authorized" ]; then
    printf '[usb-watchdog] %s toggling %s/authorized\n' "$(date +%T)" "$dev"
    echo 0 > "$dev/authorized" || return 1
    sleep 1
    echo 1 > "$dev/authorized" || return 1
    return 0
  fi

  if command -v usbreset >/dev/null 2>&1 && [ -d /dev/bus/usb ]; then
    printf '[usb-watchdog] %s usbreset %s:%s\n' "$(date +%T)" "$VID" "$PID"
    usbreset "$VID:$PID"
    return $?
  fi

  printf '[usb-watchdog] cannot reset %s: /sys is read-only and no /dev/bus/usb+usbreset\n' \
    "$dev" >&2
  return 1
}

attempts=0
absent_since=0
warned_unwritable=0

while true; do
  if adb_has_serial; then
    absent_since=0
    continue
  fi

  if dev="$(find_usb_device)"; then
    now="$(date +%s)"
    if [ "$absent_since" -eq 0 ]; then
      absent_since="$now"
    fi
    if [ $((now - absent_since)) -ge "$GRACE" ]; then
      if reset_usb "$dev"; then
        attempts=$((attempts + 1))
        absent_since=0
        if [ "$MAX_ATTEMPTS" -gt 0 ] && [ "$attempts" -ge "$MAX_ATTEMPTS" ]; then
          printf '[usb-watchdog] reached MAX_ATTEMPTS=%s\n' "$MAX_ATTEMPTS"
          exit 0
        fi
      else
        if [ "$warned_unwritable" -eq 0 ]; then
          warned_unwritable=1
          printf '[usb-watchdog] reset unavailable here; run this script on the host\n' >&2
        fi
        absent_since=0
      fi
    fi
  else
    # USB device is gone (phone rebooting): restart the grace timer.
    absent_since=0
  fi

  sleep "$INTERVAL"
done
