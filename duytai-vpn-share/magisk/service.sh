#!/system/bin/sh
# late_start: always run zero-touch daemon (Magisk + KernelSU)
MODDIR="${0%/*}"
BIN="$MODDIR/system/bin/duytai-vpnshare"
[ -x "$BIN" ] || BIN=/system/bin/duytai-vpnshare
(
  # Wait for netd / VpnService / wifi
  sleep 25
  [ -x "$BIN" ] || exit 0
  "$BIN" boot
) &
