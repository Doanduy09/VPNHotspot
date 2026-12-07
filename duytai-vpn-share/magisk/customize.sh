#!/system/bin/sh
SKIPUNZIP=0
ui_print "=========================================="
ui_print " Duytai VPN Share v0.3.1 (Samsung/KernelSU)"
ui_print "=========================================="
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/system/bin/duytai-vpnshare" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/boot-completed.sh" 0 0 0755
mkdir -p /data/adb/duytai-vpnshare
touch /data/adb/duytai-vpnshare/autostart
rm -f /data/adb/duytai-vpnshare/disable
ui_print "- Zero-touch ON"
ui_print "- Reboot → bật v2flyNG → bật Hotspot"
ui_print "- Nếu fail: su -c duytai-vpnshare diagnose"
ui_print "=========================================="
