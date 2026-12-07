#!/system/bin/sh
# Duytai VPN Share v0.2.0 — root engine (v2flyNG / v2rayNG / Clash Meta → system tether)
# Apache-2.0 — routing ideas inspired by Mygod/VPNHotspot (tether_offload + MASQUERADE).
# All netfilter mutations are tagged comment=duytai-vpnshare and reversible via `stop`/`clean`.

set -eu

VERSION="0.3.0"
TAG="duytai-vpnshare"
STATE_DIR="${STATE_DIR:-/data/adb/duytai-vpnshare}"
# Zero-touch: auto ON unless user creates disable flag
FLAG_DISABLE="$STATE_DIR/disable"
FLAG_AUTO="$STATE_DIR/autostart"
FLAG_RUN="$STATE_DIR/running"
FLAG_OFFLOAD="$STATE_DIR/offload_prev"
FLAG_IPV6="$STATE_DIR/ipv6_forward_prev"
LOCK_FILE="$STATE_DIR/lock"
WATCH_PID="$STATE_DIR/watchdog.pid"
DAEMON_PID="$STATE_DIR/daemon.pid"
CHAIN="DUYTAI_VPNSHARE"
CHAIN_NAT="DUYTAI_VPNSHARE_NAT"
CHAIN6="DUYTAI_VPNSHARE6"
COMMENT="duytai-vpnshare"
WATCH_SEC="${WATCH_SEC:-3}"
DAEMON_SEC="${DAEMON_SEC:-2}"

log() { log -t "$TAG" "$1" 2>/dev/null || echo "[$TAG] $1"; }

need_root() {
  if [ "$(id -u)" != "0" ]; then
    echo "Need root (su)." >&2
    exit 1
  fi
}

ensure_state() {
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  chmod 700 "$STATE_DIR" 2>/dev/null || true
}

with_lock() {
  ensure_state
  # flock may be missing on some Android; fall back to mkdir lock
  if command -v flock >/dev/null 2>&1; then
    flock -w 15 "$LOCK_FILE" "$@"
  else
    i=0
    while ! mkdir "$LOCK_FILE.d" 2>/dev/null; do
      i=$((i + 1))
      [ "$i" -lt 30 ] || { echo "lock busy"; exit 9; }
      sleep 0.5
    done
    "$@"
    r=$?
    rmdir "$LOCK_FILE.d" 2>/dev/null || true
    return $r
  fi
}

iface_up() {
  [ -d "/sys/class/net/$1" ] || return 1
  # operstate may be unknown on some USB; accept UP flag from ip
  if command -v ip >/dev/null 2>&1; then
    ip -o link show "$1" 2>/dev/null | grep -q ',UP' && return 0
  fi
  [ -f "/sys/class/net/$1/operstate" ] || return 0
  st=$(cat "/sys/class/net/$1/operstate" 2>/dev/null || echo unknown)
  case "$st" in
    up|unknown) return 0 ;;
    *) return 1 ;;
  esac
}

# VPN upstream: prefer tun* that looks like Android VpnService / Xray / Meta
find_vpn_iface() {
  # 1) default route via tun*
  if command -v ip >/dev/null 2>&1; then
    via=$(ip -4 route show default 2>/dev/null | awk '{
      for (i=1;i<=NF;i++) if ($i=="dev") { print $(i+1); exit }
    }')
    case "$via" in
      tun*|meta*|wvpn*|utun*) echo "$via"; return 0 ;;
    esac
  fi
  # 2) first UP tun*
  for i in /sys/class/net/tun* /sys/class/net/meta /sys/class/net/wvpn; do
    [ -e "$i" ] || continue
    n=$(basename "$i")
    iface_up "$n" || continue
    echo "$n"
    return 0
  done
  return 1
}

# Downstream tether: AP / USB / Ethernet — NEVER wlan0 (usually STA uplink)
find_tether_ifaces() {
  out=""
  add() {
    n="$1"
    case "$n" in
      wlan0|lo|dummy*|rmnet*|ccmni*|ifb*|sit*|ip6tnl*|gre*|bond*) return 0 ;;
    esac
    iface_up "$n" || return 0
    case " $out " in
      *" $n "*) ;;
      *) out="$out $n" ;;
    esac
  }
  for name in wlan1 wlan2 ap0 softap0 soft_ap0 p2p0 p2p-wlan0-0 rndis0 usb0 ncm0 eth0; do
    [ -d "/sys/class/net/$name" ] && add "$name"
  done
  for i in /sys/class/net/*; do
    n=$(basename "$i")
    case "$n" in
      ap*|softap*|soft_ap*|p2p-*|rndis*|usb*|ncm*|wlan[1-9]*) add "$n" ;;
    esac
  done
  # trim
  echo "$out" | xargs
}

ipt() { iptables "$@"; }
ipt6() { command -v ip6tables >/dev/null 2>&1 && ip6tables "$@" || true; }

disable_tether_offload() {
  prev=$(settings get global tether_offload_disabled 2>/dev/null || echo "")
  printf '%s' "$prev" > "$FLAG_OFFLOAD"
  settings put global tether_offload_disabled 1 2>/dev/null || true
  log "tether_offload_disabled=1 (prev=$prev)"
}

restore_tether_offload() {
  if [ -f "$FLAG_OFFLOAD" ]; then
    prev=$(cat "$FLAG_OFFLOAD")
    case "$prev" in
      ""|null) settings put global tether_offload_disabled 0 2>/dev/null || true ;;
      *) settings put global tether_offload_disabled "$prev" 2>/dev/null || true ;;
    esac
    rm -f "$FLAG_OFFLOAD"
  fi
}

sysctl_prep() {
  echo 1 > /proc/sys/net/ipv4/ip_forward
  # Avoid asymmetric path drops on tether clients
  for f in /proc/sys/net/ipv4/conf/*/rp_filter; do
    echo 0 > "$f" 2>/dev/null || true
  done
  # IPv6: block forwarding by default for stable VPN share (many VPN stacks are IPv4-only)
  if [ -f /proc/sys/net/ipv6/conf/all/forwarding ]; then
    prev6=$(cat /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null || echo 0)
    printf '%s' "$prev6" > "$FLAG_IPV6"
    echo 0 > /proc/sys/net/ipv6/conf/all/forwarding
  fi
}

restore_ipv6_forward() {
  if [ -f "$FLAG_IPV6" ]; then
    prev=$(cat "$FLAG_IPV6")
    echo "${prev:-0}" > /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null || true
    rm -f "$FLAG_IPV6"
  fi
}

flush_rules() {
  ipt -t filter -D FORWARD -j "$CHAIN" 2>/dev/null || true
  ipt -t filter -F "$CHAIN" 2>/dev/null || true
  ipt -t filter -X "$CHAIN" 2>/dev/null || true
  ipt -t nat -D POSTROUTING -j "$CHAIN_NAT" 2>/dev/null || true
  ipt -t nat -F "$CHAIN_NAT" 2>/dev/null || true
  ipt -t nat -X "$CHAIN_NAT" 2>/dev/null || true
  # Drop any leftover marked rules (interrupted runs)
  while ipt -t filter -D FORWARD -m comment --comment "$COMMENT" -j ACCEPT 2>/dev/null; do :; done
  while ipt -t nat -D POSTROUTING -m comment --comment "$COMMENT" -j MASQUERADE 2>/dev/null; do :; done
  ipt6 -t filter -D FORWARD -j "$CHAIN6" 2>/dev/null || true
  ipt6 -t filter -F "$CHAIN6" 2>/dev/null || true
  ipt6 -t filter -X "$CHAIN6" 2>/dev/null || true
}

apply_rules() {
  vpn="$1"
  shift
  tethers="$*"
  [ -n "$vpn" ] && [ -n "$tethers" ] || return 1

  sysctl_prep
  flush_rules

  ipt -t filter -N "$CHAIN" 2>/dev/null || ipt -t filter -F "$CHAIN"
  ipt -t nat -N "$CHAIN_NAT" 2>/dev/null || ipt -t nat -F "$CHAIN_NAT"
  ipt -t filter -C FORWARD -j "$CHAIN" 2>/dev/null || ipt -t filter -I FORWARD 1 -j "$CHAIN"
  ipt -t nat -C POSTROUTING -j "$CHAIN_NAT" 2>/dev/null || ipt -t nat -I POSTROUTING 1 -j "$CHAIN_NAT"

  # Drop IPv6 from tether clients (prevents leak / broken dual-stack)
  ipt6 -t filter -N "$CHAIN6" 2>/dev/null || ipt6 -t filter -F "$CHAIN6"
  ipt6 -t filter -C FORWARD -j "$CHAIN6" 2>/dev/null || ipt6 -t filter -I FORWARD 1 -j "$CHAIN6"

  for t in $tethers; do
    [ -d "/sys/class/net/$t" ] || continue
    ipt -t filter -A "$CHAIN" -i "$t" -o "$vpn" -m comment --comment "$COMMENT" -j ACCEPT
    ipt -t filter -A "$CHAIN" -i "$vpn" -o "$t" -m state --state RELATED,ESTABLISHED -m comment --comment "$COMMENT" -j ACCEPT
    # DNS to VPN (UDP/TCP 53) — clients often use gateway as DNS
    ipt -t filter -A "$CHAIN" -i "$t" -p udp --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
    ipt -t filter -A "$CHAIN" -i "$t" -p tcp --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
    ipt -t nat -A "$CHAIN_NAT" -o "$vpn" -m comment --comment "$COMMENT" -j MASQUERADE
    ipt6 -t filter -A "$CHAIN6" -i "$t" -m comment --comment "$COMMENT" -j REJECT --reject-with icmp6-adm-prohibited
    log "forward $t <-> $vpn (+DNS, v6-block)"
  done
}

stop_watchdog() {
  if [ -f "$WATCH_PID" ]; then
    kill "$(cat "$WATCH_PID")" 2>/dev/null || true
    rm -f "$WATCH_PID"
  fi
  # also kill any leftover by pattern
  pkill -f "duytai-vpnshare-watchdog" 2>/dev/null || true
}

start_watchdog() {
  stop_watchdog
  # Subshell marked for pkill; loop heals iface/rule drift
  (
    echo "duytai-vpnshare-watchdog" >/dev/null
    while [ -f "$FLAG_RUN" ]; do
      heal_if_needed || true
      sleep "$WATCH_SEC"
    done
  ) &
  echo $! > "$WATCH_PID"
  log "watchdog pid=$(cat "$WATCH_PID") every ${WATCH_SEC}s"
}

heal_if_needed() {
  [ -f "$FLAG_RUN" ] || return 0
  vpn=$(find_vpn_iface) || { log "heal: VPN down"; return 0; }
  tethers=$(find_tether_ifaces)
  [ -n "$tethers" ] || { log "heal: no tether"; return 0; }
  last=$(cat "$STATE_DIR/vpn_iface" 2>/dev/null || true)
  last_t=$(cat "$STATE_DIR/tether_ifaces" 2>/dev/null || true)
  if [ "$vpn" != "$last" ] || [ "$tethers" != "$last_t" ] || ! ipt -t filter -L "$CHAIN" >/dev/null 2>&1; then
    log "heal: re-apply vpn=$vpn tether=$tethers"
    apply_rules "$vpn" $tethers
    echo "$vpn" > "$STATE_DIR/vpn_iface"
    echo "$tethers" > "$STATE_DIR/tether_ifaces"
  fi
}

do_start() {
  need_root
  ensure_state
  vpn=$(find_vpn_iface) || {
    echo "ERR:NO_VPN — Bật v2flyNG/v2rayNG (VpnService) trước." >&2
    exit 2
  }
  tethers=$(find_tether_ifaces)
  if [ -z "$tethers" ]; then
    echo "ERR:NO_TETHER — Bật Hotspot Wi-Fi hoặc USB tethering trước." >&2
    exit 3
  fi
  disable_tether_offload
  apply_rules "$vpn" $tethers
  echo "$vpn" > "$STATE_DIR/vpn_iface"
  echo "$tethers" > "$STATE_DIR/tether_ifaces"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$FLAG_RUN" 2>/dev/null || date +%s > "$FLAG_RUN"
  start_watchdog
  echo "OK version=$VERSION vpn=$vpn tether=$tethers"
}

do_stop() {
  need_root
  ensure_state
  stop_watchdog
  flush_rules
  restore_tether_offload
  restore_ipv6_forward
  rm -f "$FLAG_RUN" "$STATE_DIR/vpn_iface" "$STATE_DIR/tether_ifaces"
  echo "OK stopped"
}

do_clean() {
  need_root
  ensure_state
  stop_watchdog
  flush_rules
  restore_tether_offload
  restore_ipv6_forward
  rm -f "$FLAG_RUN" "$STATE_DIR/vpn_iface" "$STATE_DIR/tether_ifaces" "$WATCH_PID"
  echo "OK cleaned"
}

do_status() {
  ensure_state
  vpn=$(find_vpn_iface 2>/dev/null || true)
  tether=$(find_tether_ifaces)
  running=no
  [ -f "$FLAG_RUN" ] && running=yes
  chain=absent
  ipt -t filter -L "$CHAIN" >/dev/null 2>&1 && chain=present
  offload=$(settings get global tether_offload_disabled 2>/dev/null || echo "?")
  zt=false
  auto_enabled && zt=true
  if [ "${1:-}" = "--json" ]; then
    printf '{"version":"%s","running":%s,"vpn":"%s","tether":"%s","chain":"%s","tether_offload_disabled":"%s","zerotouch":%s}\n' \
      "$VERSION" \
      "$([ "$running" = yes ] && echo true || echo false)" \
      "${vpn:-}" \
      "$(echo "$tether" | xargs | sed 's/ /,/g')" \
      "$chain" \
      "$offload" \
      "$zt"
  else
    echo "version=$VERSION"
    echo "running=$running"
    echo "vpn=${vpn:-none}"
    echo "tether=${tether:-none}"
    echo "chain=$chain"
    echo "tether_offload_disabled=$offload"
    echo "zerotouch=$zt"
    [ -f "$STATE_DIR/vpn_iface" ] && echo "last_vpn=$(cat "$STATE_DIR/vpn_iface")"
    [ -f "$STATE_DIR/tether_ifaces" ] && echo "last_tether=$(cat "$STATE_DIR/tether_ifaces")"
  fi
}

do_wait_start() {
  need_root
  ensure_state
  timeout_s="${1:-45}"
  i=0
  while [ "$i" -lt "$timeout_s" ]; do
    if find_vpn_iface >/dev/null 2>&1 && [ -n "$(find_tether_ifaces)" ]; then
      with_lock do_start
      return $?
    fi
    i=$((i + 1))
    sleep 1
  done
  echo "ERR:TIMEOUT — hết ${timeout_s}s chờ VPN+hotspot." >&2
  exit 4
}

auto_enabled() {
  # Default ON after Magisk/KernelSU install. Opt-out: `duytai-vpnshare disable`
  [ -f "$FLAG_DISABLE" ] && return 1
  return 0
}

# Forever supervisor: when VPN + tether appear → share; when either gone → stop.
# User only opens v2flyNG + Hotspot — no CLI.
daemon_loop() {
  need_root
  ensure_state
  touch "$FLAG_AUTO"
  echo $$ > "$DAEMON_PID"
  log "daemon v$VERSION started (zero-touch)"
  while true; do
    if ! auto_enabled; then
      if [ -f "$FLAG_RUN" ]; then
        with_lock do_stop || true
      fi
      sleep "$DAEMON_SEC"
      continue
    fi
    vpn_ok=0
    tether_ok=0
    find_vpn_iface >/dev/null 2>&1 && vpn_ok=1
    [ -n "$(find_tether_ifaces)" ] && tether_ok=1
    if [ "$vpn_ok" -eq 1 ] && [ "$tether_ok" -eq 1 ]; then
      if [ ! -f "$FLAG_RUN" ]; then
        log "daemon: VPN+tether ready → start"
        with_lock do_start || true
      else
        with_lock heal_if_needed || true
      fi
    else
      if [ -f "$FLAG_RUN" ]; then
        log "daemon: VPN/tether gone → stop"
        with_lock do_stop || true
      fi
    fi
    sleep "$DAEMON_SEC"
  done
}

start_daemon() {
  need_root
  ensure_state
  stop_daemon
  # Mark so Magisk/KernelSU service can find us
  (
    echo "duytai-vpnshare-daemon" >/dev/null
    daemon_loop
  ) &
  echo $! > "$DAEMON_PID"
  echo "OK daemon pid=$(cat "$DAEMON_PID") zero-touch=on"
}

stop_daemon() {
  if [ -f "$DAEMON_PID" ]; then
    kill "$(cat "$DAEMON_PID")" 2>/dev/null || true
    rm -f "$DAEMON_PID"
  fi
  pkill -f "duytai-vpnshare-daemon" 2>/dev/null || true
}

boot_try() {
  need_root
  ensure_state
  touch "$FLAG_AUTO"
  if ! auto_enabled; then
    log "boot: disabled by user"
    exit 0
  fi
  log "boot: starting zero-touch daemon"
  start_daemon
}

cmd="${1:-}"
[ "$#" -gt 0 ] && shift
case "$cmd" in
  start) with_lock do_start ;;
  stop) with_lock do_stop ;;
  clean) with_lock do_clean; stop_daemon ;;
  status) do_status "${1:-}" ;;
  heal) need_root; ensure_state; with_lock heal_if_needed; echo OK ;;
  wait-start) with_lock do_wait_start "${1:-45}" ;;
  daemon) start_daemon ;;
  daemon-stop) need_root; stop_daemon; echo "OK daemon stopped" ;;
  enable) need_root; ensure_state; rm -f "$FLAG_DISABLE"; touch "$FLAG_AUTO"; echo "zero-touch on" ;;
  disable) need_root; ensure_state; touch "$FLAG_DISABLE"; with_lock do_stop || true; echo "zero-touch off" ;;
  autostart-on) need_root; ensure_state; rm -f "$FLAG_DISABLE"; touch "$FLAG_AUTO"; echo "autostart on" ;;
  autostart-off) need_root; ensure_state; touch "$FLAG_DISABLE"; echo "autostart off" ;;
  boot) boot_try ;;
  version) echo "$VERSION" ;;
  *)
    echo "Duytai VPN Share $VERSION (zero-touch Magisk/KernelSU)"
    echo "Usage: duytai-vpnshare {start|stop|clean|status|daemon|enable|disable|boot|version}"
    exit 1
    ;;
esac
