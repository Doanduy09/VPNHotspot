#!/system/bin/sh
# Magisk module installer (v20+)
SKIPUNZIP=0
ui_print "- Duytai VPN Share $MODPATH"
# Binary is already at system/bin/duytai-vpnshare in the zip
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/system/bin/duytai-vpnshare" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
ui_print "- Done. Reboot, then: su -c duytai-vpnshare start"
ui_print "- Flow: v2flyNG connect → Hotspot ON → duytai-vpnshare start"
