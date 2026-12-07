#!/system/bin/sh
MODDIR="${0%/*}"
BIN="$MODDIR/system/bin/duytai-vpnshare"
(
  # Wait for late_start / netd
  sleep 20
  if [ -x "$BIN" ]; then
    "$BIN" boot
  elif [ -x /system/bin/duytai-vpnshare ]; then
    /system/bin/duytai-vpnshare boot
  fi
) &
