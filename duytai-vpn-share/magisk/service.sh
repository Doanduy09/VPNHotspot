#!/system/bin/sh
# Magisk late_start service — optional autostart
MODDIR="${0%/*}"
(
  sleep 15
  if [ -x "$MODDIR/system/bin/duytai-vpnshare" ]; then
    "$MODDIR/system/bin/duytai-vpnshare" boot
  elif [ -x /system/bin/duytai-vpnshare ]; then
    /system/bin/duytai-vpnshare boot
  fi
) &
