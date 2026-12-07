#!/system/bin/sh
# Magisk + KernelSU module installer — zero-touch after reboot
SKIPUNZIP=0
ui_print "=========================================="
ui_print " Duytai VPN Share v0.3.0 (zero-touch)"
ui_print " Magisk / KernelSU"
ui_print "=========================================="
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/system/bin/duytai-vpnshare" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
mkdir -p /data/adb/duytai-vpnshare
touch /data/adb/duytai-vpnshare/autostart
rm -f /data/adb/duytai-vpnshare/disable
ui_print "- Đã BẬT zero-touch sẵn"
ui_print "- Chỉ cần: Reboot → bật v2flyNG → bật Hotspot"
ui_print "- Module tự share, KHÔNG cần gõ lệnh"
ui_print "- Tắt tự động: su -c duytai-vpnshare disable"
ui_print "=========================================="
