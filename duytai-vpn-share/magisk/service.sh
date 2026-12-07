#!/system/bin/sh
MODDIR="${0%/*}"
BIN="$MODDIR/system/bin/duytai-vpnshare"
[ -x "$BIN" ] || BIN=/system/bin/duytai-vpnshare
(
  sleep 20
  [ -x "$BIN" ] && "$BIN" boot
) &
