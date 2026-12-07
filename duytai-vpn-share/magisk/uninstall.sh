#!/system/bin/sh
# Best-effort cleanup when Magisk module is removed
if [ -x /system/bin/duytai-vpnshare ]; then
  /system/bin/duytai-vpnshare clean 2>/dev/null || true
elif [ -x "$MODPATH/system/bin/duytai-vpnshare" ]; then
  "$MODPATH/system/bin/duytai-vpnshare" clean 2>/dev/null || true
fi
rm -rf /data/adb/duytai-vpnshare 2>/dev/null || true
