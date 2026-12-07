#!/system/bin/sh
# KernelSU (+ Magisk) boot-completed hook — ensure zero-touch daemon is up
MODDIR="${0%/*}"
BIN="$MODDIR/system/bin/duytai-vpnshare"
[ -x "$BIN" ] || BIN=/system/bin/duytai-vpnshare
[ -x "$BIN" ] || exit 0
"$BIN" boot
