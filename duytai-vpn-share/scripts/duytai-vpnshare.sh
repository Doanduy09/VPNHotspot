#!/system/bin/sh
# Duytai VPN Share — root engine (v2flyNG / v2rayNG → tether)
# Apache-2.0 — inspired by routing ideas in Mygod/VPNHotspot

set -eu

TAG="duytai-vpnshare"
STATE_DIR="${STATE_DIR:-/data/adb/duytai-vpnshare}"
FLAG_AUTO="$STATE_DIR/autostart"
FLAG_RUN="$STATE_DIR/running"
FLAG_OFFLOAD="$STATE_DIR/offload_prev"
CHAIN="DUYTAI_VPNSHARE"
WATCH_PID="$STATE_DIR/watchdog.pid"

log() { log -t "$TAG" "$1" 2>/dev/null || echo "[$TAG] $1"; }

need_root() {
  if [ "$(id -u)" != "0" ]; then
    echo "Need root (su)." >&2
    exit 1
  fi
}

ensure_state() {
  mkdir -p "$STATE_DIR"
}

# Prefer tun interfaces owned by VPN apps (v2ray / v2fly / clash / sing-box)
find_vpn_iface() {
  for i in /sys/class/net/tun*; do
    [ -e "$i" ] || continue
    basename "$i"
    return 0
  done
  # Some stacks use meta / wvpn / tun2
  for name in tun0 tun1 tun2 meta wvpn; do
    if [ -d "/sys/class/net/$name" ]; then
      echo "$name"
      return 0
    fi
  done
  return 1
}

# Common Android tether ifaces
find_tether_ifaces() {
  found=""
  for name in wlan1 wlan2 ap0 softap0 rndis0 usb0 ncm0 eth0; do
    if [ -d "/sys/class/net/$name" ]; then
      # skip if no carrier and not usb (usb may come later)
      found="$found $name"
    fi
  done
  # Also any iface matching ap/wlan tether patterns with IPv4
  for i in /sys/class/net/*; do
    n=$(basename "$i")
    case "$n" in
      wlan*|ap*|softap*|rndis*|usb*|ncm*)
        echo "$found" | grep -q "$n" && continue
        found="$found $n"
        ;;
    esac
  done
  echo "$found" | xargs
}

ipt() {
  if command -v iptables >/dev/null 2>&1; then
    iptables "$@"
  else
    echo "iptables missing" >&2
    return 1
  fi
}

ip6() {
  command -v ip6tables >/dev/null 2>&1 && ip6tables "$@" || true
}

disable_tether_offload() {
  prev=$(settings get global tether_offload_disabled 2>/dev/null || echo "")
  echo "$prev" > "$FLAG_OFFLOAD"
  settings put global tether_offload_disabled 1 2>/dev/null || true
  log "tether_offload_disabled=1 (prev=$prev)"
}

restore_tether_offload() {
  if [ -f "$FLAG_OFFLOAD" ]; then
    prev=$(cat "$FLAG_OFFLOAD")
    if [ -n "$prev" ] && [ "$prev" != "null" ]; then
      settings put global tether_offload_disabled "$prev" 2>/dev/null || true
    else
      settings put global tether_offload_disabled 0 2>/dev/null || true
    fi
    rm -f "$FLAG_OFFLOAD"
  fi
}

flush_rules() {
  ipt -t filter -D FORWARD -j "$CHAIN" 2>/dev/null || true
  ipt -t filter -F "$CHAIN" 2>/dev/null || true
  ipt -t filter -X "$CHAIN" 2>/dev/null || true
  ipt -t nat -D POSTROUTING -j "${CHAIN}_NAT" 2>/dev/null || true
  ipt -t nat -F "${CHAIN}_NAT" 2>/dev/null || true
  ipt -t nat -X "${CHAIN}_NAT" 2>/dev/null || true
  # loose cleanup of our comments
  while ipt -t nat -D POSTROUTING -m comment --comment duytai-vpnshare -j MASQUERADE 2>/dev/null; do :; done
}

apply_rules() {
  vpn="$1"
  shift
  tethers="$*"
  [ -n "$vpn" ] || return 1
  [ -n "$tethers" ] || return 1

  echo 1 > /proc/sys/net/ipv4/ip_forward

  ipt -t filter -N "$CHAIN" 2>/dev/null || ipt -t filter -F "$CHAIN"
  ipt -t nat -N "${CHAIN}_NAT" 2>/dev/null || ipt -t nat -F "${CHAIN}_NAT"

  # Ensure jump once
  ipt -t filter -C FORWARD -j "$CHAIN" 2>/dev/null || ipt -t filter -I FORWARD 1 -j "$CHAIN"
  ipt -t nat -C POSTROUTING -j "${CHAIN}_NAT" 2>/dev/null || ipt -t nat -I POSTROUTING 1 -j "${CHAIN}_NAT"

  for t in $tethers; do
    [ -d "/sys/class/net/$t" ] || continue
    # tether → VPN
    ipt -t filter -A "$CHAIN" -i "$t" -o "$vpn" -j ACCEPT
    ipt -t filter -A "$CHAIN" -i "$vpn" -o "$t" -m state --state RELATED,ESTABLISHED -j ACCEPT
    ipt -t nat -A "${CHAIN}_NAT" -o "$vpn" -j MASQUERADE
    log "forward $t <-> $vpn"
  done
}

start_share() {
  need_root
  ensure_state
  vpn=$(find_vpn_iface) || {
    echo "No VPN tun* interface. Connect v2flyNG first." >&2
    exit 2
  }
  tethers=$(find_tether_ifaces)
  if [ -z "$tethers" ]; then
    echo "No tether iface yet. Turn on Wi-Fi hotspot (or USB tethering), then retry." >&2
    exit 3
  fi

  disable_tether_offload
  flush_rules
  apply_rules "$vpn" $tethers
  echo "$vpn" > "$STATE_DIR/vpn_iface"
  echo "$tethers" > "$STATE_DIR/tether_ifaces"
  date +%s > "$FLAG_RUN"
  start_watchdog
  echo "OK: sharing VPN($vpn) → tether($tethers)"
}

stop_share() {
  need_root
  ensure_state
  stop_watchdog
  flush_rules
  restore_tether_offload
  rm -f "$FLAG_RUN" "$STATE_DIR/vpn_iface" "$STATE_DIR/tether_ifaces"
  echo "OK: stopped"
}

status_share() {
  ensure_state
  echo "running_file=$([ -f "$FLAG_RUN" ] && echo yes || echo no)"
  echo "vpn=$(find_vpn_iface 2>/dev/null || echo none)"
  echo "tether=$(find_tether_ifaces)"
  if [ -f "$STATE_DIR/vpn_iface" ]; then
    echo "last_vpn=$(cat "$STATE_DIR/vpn_iface")"
    echo "last_tether=$(cat "$STATE_DIR/tether_ifaces" 2>/dev/null || true)"
  fi
  ipt -t filter -S "$CHAIN" 2>/dev/null || echo "chain: absent"
}

heal_if_needed() {
  [ -f "$FLAG_RUN" ] || return 0
  vpn=$(find_vpn_iface) || {
    log "VPN down — waiting"
    return 0
  }
  tethers=$(find_tether_ifaces)
  [ -n "$tethers" ] || return 0
  last=$(cat "$STATE_DIR/vpn_iface" 2>/dev/null || true)
  # Re-apply if iface changed or chain missing
  if [ "$vpn" != "$last" ] || ! ipt -t filter -L "$CHAIN" >/dev/null 2>&1; then
    log "heal: re-apply $vpn / $tethers"
    flush_rules
    apply_rules "$vpn" $tethers
    echo "$vpn" > "$STATE_DIR/vpn_iface"
    echo "$tethers" > "$STATE_DIR/tether_ifaces"
  fi
}

start_watchdog() {
  stop_watchdog
  (
    while [ -f "$FLAG_RUN" ]; do
      heal_if_needed
      sleep 3
    done
  ) &
  echo $! > "$WATCH_PID"
  log "watchdog pid $(cat "$WATCH_PID")"
}

stop_watchdog() {
  if [ -f "$WATCH_PID" ]; then
    kill "$(cat "$WATCH_PID")" 2>/dev/null || true
    rm -f "$WATCH_PID"
  fi
}

autostart_enable() {
  need_root
  ensure_state
  touch "$FLAG_AUTO"
  echo "autostart on"
}

autostart_disable() {
  need_root
  ensure_state
  rm -f "$FLAG_AUTO"
  echo "autostart off"
}

# Magisk late_start: wait for VPN+tether then start if flag set
boot_try() {
  need_root
  ensure_state
  [ -f "$FLAG_AUTO" ] || exit 0
  i=0
  while [ "$i" -lt 60 ]; do
    if find_vpn_iface >/dev/null 2>&1 && [ -n "$(find_tether_ifaces)" ]; then
      start_share && exit 0
    fi
    i=$((i + 1))
    sleep 2
  done
  log "boot_try: gave up waiting for VPN/tether"
}

cmd="${1:-}"
case "$cmd" in
  start) start_share ;;
  stop) stop_share ;;
  status) status_share ;;
  heal) need_root; ensure_state; heal_if_needed ;;
  autostart-on) autostart_enable ;;
  autostart-off) autostart_disable ;;
  boot) boot_try ;;
  *)
    echo "Usage: duytai-vpnshare {start|stop|status|heal|autostart-on|autostart-off|boot}"
    exit 1
    ;;
esac
