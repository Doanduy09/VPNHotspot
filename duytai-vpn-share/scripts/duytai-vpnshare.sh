#!/system/bin/sh
# Duytai VPN Share v0.3.1 — zero-touch VPN→tether (v2flyNG / KernelSU / Magisk / Samsung)
# Apache-2.0 — ndc + iptables patterns inspired by Mygod/VPNHotspot routing.md

set -eu

VERSION="0.3.1"
TAG="duytai-vpnshare"
STATE_DIR="${STATE_DIR:-/data/adb/duytai-vpnshare}"
FLAG_DISABLE="$STATE_DIR/disable"
FLAG_AUTO="$STATE_DIR/autostart"
FLAG_RUN="$STATE_DIR/running"
FLAG_OFFLOAD="$STATE_DIR/offload_prev"
FLAG_IPV6="$STATE_DIR/ipv6_forward_prev"
LOCK_FILE="$STATE_DIR/lock"
WATCH_PID="$STATE_DIR/watchdog.pid"
DAEMON_PID="$STATE_DIR/daemon.pid"
LOG_FILE="$STATE_DIR/debug.log"
CHAIN="DUYTAI_VPNSHARE"
CHAIN_NAT="DUYTAI_VPNSHARE_NAT"
CHAIN6="DUYTAI_VPNSHARE6"
COMMENT="duytai-vpnshare"
WATCH_SEC="${WATCH_SEC:-3}"
DAEMON_SEC="${DAEMON_SEC:-2}"

log() {
  msg="$1"
  ts=$(date '+%H:%M:%S' 2>/dev/null || echo "")
  line="[$ts] $msg"
  log -t "$TAG" "$msg" 2>/dev/null || true
  ensure_state
  echo "$line" >> "$LOG_FILE" 2>/dev/null || true
  echo "[$TAG] $msg"
}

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
  if command -v flock >/dev/null 2>&1; then
    flock -w 20 "$LOCK_FILE" "$@"
  else
    i=0
    while ! mkdir "$LOCK_FILE.d" 2>/dev/null; do
      i=$((i + 1))
      [ "$i" -lt 40 ] || { echo "lock busy"; exit 9; }
      sleep 0.5
    done
    "$@"
    r=$?
    rmdir "$LOCK_FILE.d" 2>/dev/null || true
    return $r
  fi
}

# Prefer legacy iptables on Android when both exist (nft wrapper can silently no-op on some OEMs)
pick_iptables() {
  if [ -x /system/bin/iptables-legacy ]; then
    echo /system/bin/iptables-legacy
  elif command -v iptables-legacy >/dev/null 2>&1; then
    command -v iptables-legacy
  else
    command -v iptables
  fi
}
pick_ip6tables() {
  if [ -x /system/bin/ip6tables-legacy ]; then
    echo /system/bin/ip6tables-legacy
  elif command -v ip6tables-legacy >/dev/null 2>&1; then
    command -v ip6tables-legacy
  elif command -v ip6tables >/dev/null 2>&1; then
    command -v ip6tables
  else
    echo ""
  fi
}

IPT_BIN="$(pick_iptables 2>/dev/null || echo iptables)"
IPT6_BIN="$(pick_ip6tables 2>/dev/null || echo "")"

ipt() { "$IPT_BIN" -w 5 "$@" 2>/dev/null || "$IPT_BIN" "$@"; }
ipt6() {
  [ -n "$IPT6_BIN" ] || return 0
  "$IPT6_BIN" -w 5 "$@" 2>/dev/null || "$IPT6_BIN" "$@" 2>/dev/null || true
}

iface_exists() { [ -d "/sys/class/net/$1" ]; }

iface_has_ipv4() {
  if command -v ip >/dev/null 2>&1; then
    ip -4 -o addr show dev "$1" 2>/dev/null | grep -q 'inet '
    return $?
  fi
  return 0
}

# VPN: ANY tun*/meta/wvpn that exists (VpnService). Do NOT trust main default route alone —
# Android policy routing often keeps default on wlan0/rmnet while VPN is tun0.
find_vpn_iface() {
  for n in tun0 tun1 tun2 tun3 tun4 meta wvpn; do
    iface_exists "$n" || continue
    echo "$n"
    return 0
  done
  for i in /sys/class/net/tun*; do
    [ -e "$i" ] || continue
    basename "$i"
    return 0
  done
  return 1
}

# Tether/hotspot downstream. Samsung often uses swlan0. Never use wlan0 STA / rmnet.
find_tether_ifaces() {
  out=""
  add() {
    n="$1"
    case "$n" in
      ""|lo|wlan0|dummy*|rmnet*|ccmni*|ifb*|sit*|ip6tnl*|gre*|bond*|tun*|meta|wvpn|v4-*) return 0 ;;
    esac
    iface_exists "$n" || return 0
    case " $out " in
      *" $n "*) ;;
      *) out="$out $n" ;;
    esac
  }

  # Known SoftAP / USB names (Samsung swlan0 is critical)
  for name in swlan0 swlan1 ap0 ap1 softap0 soft_ap0 dualap0 \
              wlan1 wlan2 wlan3 p2p0 p2p-wlan0-0 p2p-p2p0-0 \
              rndis0 usb0 ncm0 eth0; do
    add "$name"
  done

  for i in /sys/class/net/*; do
    n=$(basename "$i")
    case "$n" in
      swlan*|ap*|softap*|soft_ap*|dualap*|p2p-*|p2p[0-9]*|rndis*|usb*|ncm*|wlan[1-9]*)
        add "$n"
        ;;
    esac
  done

  # Heuristic: private AP gateway IPs on unknown ifaces (excl. STA wlan0)
  if command -v ip >/dev/null 2>&1; then
    ip -4 -o addr show 2>/dev/null | while read -r _ num dev rest; do
      case "$dev" in wlan0|lo|tun*|rmnet*|ccmni*) continue ;; esac
      echo "$rest" | grep -Eq 'inet (192\.168\.(43|42|75|137|150|0)\.|10\.0\.0\.|172\.2[0-9]\.)' || continue
      add "$dev"
    done
  fi

  # Prefer ifaces that already have IPv4 (active SoftAP)
  preferred=""
  others=""
  for n in $out; do
    if iface_has_ipv4 "$n"; then
      preferred="$preferred $n"
    else
      others="$others $n"
    fi
  done
  echo "$preferred $others" | xargs
}

disable_tether_offload() {
  prev=$(settings get global tether_offload_disabled 2>/dev/null || echo "")
  printf '%s' "$prev" > "$FLAG_OFFLOAD"
  settings put global tether_offload_disabled 1 2>/dev/null || true
  # Samsung / QCOM also honor this developer setting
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
  for f in /proc/sys/net/ipv4/conf/*/rp_filter; do
    echo 0 > "$f" 2>/dev/null || true
  done
  for f in /proc/sys/net/ipv4/conf/*/forwarding; do
    echo 1 > "$f" 2>/dev/null || true
  done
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

# Upstream VPN Hotspot uses named ndc ipfwd + ndc nat enable (routing.md).
ndc_enable_pair() {
  down="$1"
  up="$2"
  if command -v ndc >/dev/null 2>&1; then
    ndc ipfwd enable "duytai_${down}" 2>/dev/null || ndc ipfwd enable tethering 2>/dev/null || true
    # API: ndc nat enable <downstream> <upstream> 0
    ndc nat enable "$down" "$up" 0 2>/dev/null || true
    log "ndc: ipfwd+nat $down -> $up"
  fi
}

ndc_disable_pair() {
  down="$1"
  if command -v ndc >/dev/null 2>&1; then
    ndc ipfwd disable "duytai_${down}" 2>/dev/null || true
    ndc nat disable "$down" 2>/dev/null || true
  fi
}

flush_rules() {
  if [ -f "$STATE_DIR/tether_ifaces" ]; then
    for t in $(cat "$STATE_DIR/tether_ifaces"); do
      ndc_disable_pair "$t"
    done
  fi
  ipt -t filter -D FORWARD -j "$CHAIN" 2>/dev/null || true
  ipt -t filter -F "$CHAIN" 2>/dev/null || true
  ipt -t filter -X "$CHAIN" 2>/dev/null || true
  ipt -t nat -D POSTROUTING -j "$CHAIN_NAT" 2>/dev/null || true
  ipt -t nat -F "$CHAIN_NAT" 2>/dev/null || true
  ipt -t nat -X "$CHAIN_NAT" 2>/dev/null || true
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

  log "apply ipt=$IPT_BIN vpn=$vpn tether=$tethers"
  sysctl_prep
  flush_rules

  # Open FORWARD policy path: insert our jump first
  ipt -t filter -N "$CHAIN" 2>/dev/null || ipt -t filter -F "$CHAIN"
  ipt -t nat -N "$CHAIN_NAT" 2>/dev/null || ipt -t nat -F "$CHAIN_NAT"
  ipt -t filter -C FORWARD -j "$CHAIN" 2>/dev/null || ipt -t filter -I FORWARD 1 -j "$CHAIN"
  ipt -t nat -C POSTROUTING -j "$CHAIN_NAT" 2>/dev/null || ipt -t nat -I POSTROUTING 1 -j "$CHAIN_NAT"
  # Accept all in our chain by default then specific (some OEMs drop later)
  ipt -t filter -A "$CHAIN" -m comment --comment "$COMMENT" -j ACCEPT 2>/dev/null || true

  ipt6 -t filter -N "$CHAIN6" 2>/dev/null || ipt6 -t filter -F "$CHAIN6"
  ipt6 -t filter -C FORWARD -j "$CHAIN6" 2>/dev/null || ipt6 -t filter -I FORWARD 1 -j "$CHAIN6"

  for t in $tethers; do
    iface_exists "$t" || continue
    ndc_enable_pair "$t" "$vpn"
    ipt -t filter -I "$CHAIN" 1 -i "$t" -o "$vpn" -m comment --comment "$COMMENT" -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -i "$vpn" -o "$t" -m state --state RELATED,ESTABLISHED -m comment --comment "$COMMENT" -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -i "$t" -o "$vpn" -p udp --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -i "$t" -o "$vpn" -p tcp --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
    # Broad MASQUERADE out VPN + also out any (covers OEM path quirks)
    ipt -t nat -A "$CHAIN_NAT" -o "$vpn" -m comment --comment "$COMMENT" -j MASQUERADE
    ipt -t nat -A "$CHAIN_NAT" -s 192.168.0.0/16 -o "$vpn" -m comment --comment "$COMMENT" -j MASQUERADE
    ipt -t nat -A "$CHAIN_NAT" -s 10.0.0.0/8 -o "$vpn" -m comment --comment "$COMMENT" -j MASQUERADE
    ipt6 -t filter -A "$CHAIN6" -i "$t" -m comment --comment "$COMMENT" -j REJECT --reject-with icmp6-adm-prohibited 2>/dev/null || true
    log "forward OK $t <-> $vpn"
  done
}

stop_watchdog() {
  if [ -f "$WATCH_PID" ]; then
    kill "$(cat "$WATCH_PID")" 2>/dev/null || true
    rm -f "$WATCH_PID"
  fi
  pkill -f "duytai-vpnshare-watchdog" 2>/dev/null || true
}

start_watchdog() {
  stop_watchdog
  (
    echo "duytai-vpnshare-watchdog" >/dev/null
    while [ -f "$FLAG_RUN" ]; do
      heal_if_needed || true
      sleep "$WATCH_SEC"
    done
  ) &
  echo $! > "$WATCH_PID"
}

heal_if_needed() {
  [ -f "$FLAG_RUN" ] || return 0
  vpn=$(find_vpn_iface) || { log "heal: no VPN"; return 0; }
  tethers=$(find_tether_ifaces)
  [ -n "$tethers" ] || { log "heal: no tether"; return 0; }
  last=$(cat "$STATE_DIR/vpn_iface" 2>/dev/null || true)
  last_t=$(cat "$STATE_DIR/tether_ifaces" 2>/dev/null || true)
  if [ "$vpn" != "$last" ] || [ "$tethers" != "$last_t" ] || ! ipt -t filter -L "$CHAIN" >/dev/null 2>&1; then
    log "heal re-apply $vpn / $tethers"
    apply_rules "$vpn" $tethers
    echo "$vpn" > "$STATE_DIR/vpn_iface"
    echo "$tethers" > "$STATE_DIR/tether_ifaces"
  fi
}

do_start() {
  need_root
  ensure_state
  : > "$LOG_FILE"
  vpn=$(find_vpn_iface) || {
    echo "ERR:NO_VPN — Bật v2flyNG (Connected) trước. ifaces=$(ls /sys/class/net)" >&2
    log "ERR NO_VPN"
    exit 2
  }
  tethers=$(find_tether_ifaces)
  if [ -z "$tethers" ]; then
    echo "ERR:NO_TETHER — Bật Hotspot trước. nets=$(ls /sys/class/net)" >&2
    log "ERR NO_TETHER nets=$(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"
    exit 3
  fi
  disable_tether_offload
  apply_rules "$vpn" $tethers
  echo "$vpn" > "$STATE_DIR/vpn_iface"
  echo "$tethers" > "$STATE_DIR/tether_ifaces"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$FLAG_RUN" 2>/dev/null || date +%s > "$FLAG_RUN"
  start_watchdog
  echo "OK version=$VERSION vpn=$vpn tether=$tethers ipt=$IPT_BIN"
  log "STARTED vpn=$vpn tether=$tethers"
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
  log "STOPPED"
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
  daemon=no
  [ -f "$DAEMON_PID" ] && kill -0 "$(cat "$DAEMON_PID")" 2>/dev/null && daemon=yes
  if [ "${1:-}" = "--json" ]; then
    printf '{"version":"%s","running":%s,"daemon":%s,"vpn":"%s","tether":"%s","chain":"%s","tether_offload_disabled":"%s","zerotouch":%s,"ipt":"%s"}\n' \
      "$VERSION" \
      "$([ "$running" = yes ] && echo true || echo false)" \
      "$([ "$daemon" = yes ] && echo true || echo false)" \
      "${vpn:-}" \
      "$(echo "$tether" | xargs | sed 's/ /,/g')" \
      "$chain" \
      "$offload" \
      "$zt" \
      "$IPT_BIN"
  else
    echo "version=$VERSION"
    echo "running=$running"
    echo "daemon=$daemon"
    echo "vpn=${vpn:-none}"
    echo "tether=${tether:-none}"
    echo "chain=$chain"
    echo "ipt=$IPT_BIN"
    echo "tether_offload_disabled=$offload"
    echo "zerotouch=$zt"
    echo "nets=$(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"
  fi
}

do_diagnose() {
  need_root
  ensure_state
  echo "=== Duytai VPN Share diagnose v$VERSION ==="
  echo "id=$(id)"
  echo "ipt=$IPT_BIN"
  echo "ipt6=$IPT6_BIN"
  echo "--- ifaces ---"
  ls -1 /sys/class/net 2>/dev/null || true
  echo "--- ip -4 addr ---"
  ip -4 -o addr show 2>/dev/null || true
  echo "--- ip -4 route ---"
  ip -4 route show 2>/dev/null | head -40 || true
  echo "--- detect ---"
  echo "vpn=$(find_vpn_iface 2>/dev/null || echo NONE)"
  echo "tether=$(find_tether_ifaces)"
  echo "--- module ---"
  ls -la /data/adb/modules/duytai-vpnshare/system/bin/duytai-vpnshare 2>/dev/null || echo "module binary missing"
  which duytai-vpnshare 2>/dev/null || true
  echo "--- status ---"
  do_status
  echo "--- last log ---"
  tail -30 "$LOG_FILE" 2>/dev/null || true
  echo "=== end ==="
}

do_wait_start() {
  need_root
  ensure_state
  timeout_s="${1:-60}"
  i=0
  while [ "$i" -lt "$timeout_s" ]; do
    if find_vpn_iface >/dev/null 2>&1 && [ -n "$(find_tether_ifaces)" ]; then
      with_lock do_start
      return $?
    fi
    i=$((i + 1))
    sleep 1
  done
  echo "ERR:TIMEOUT — VPN=$(find_vpn_iface 2>/dev/null || echo no) tether=$(find_tether_ifaces)" >&2
  do_diagnose >&2 || true
  exit 4
}

auto_enabled() {
  [ -f "$FLAG_DISABLE" ] && return 1
  return 0
}

stop_daemon() {
  if [ -f "$DAEMON_PID" ]; then
    kill "$(cat "$DAEMON_PID")" 2>/dev/null || true
    rm -f "$DAEMON_PID"
  fi
  pkill -f "duytai-vpnshare-daemon" 2>/dev/null || true
}

daemon_loop() {
  need_root
  ensure_state
  touch "$FLAG_AUTO"
  echo $$ > "$DAEMON_PID"
  log "daemon v$VERSION zero-touch"
  while true; do
    if ! auto_enabled; then
      [ -f "$FLAG_RUN" ] && with_lock do_stop || true
      sleep "$DAEMON_SEC"
      continue
    fi
    vpn_ok=0
    tether_ok=0
    find_vpn_iface >/dev/null 2>&1 && vpn_ok=1
    [ -n "$(find_tether_ifaces)" ] && tether_ok=1
    if [ "$vpn_ok" -eq 1 ] && [ "$tether_ok" -eq 1 ]; then
      if [ ! -f "$FLAG_RUN" ]; then
        log "daemon auto-start"
        with_lock do_start || true
      else
        with_lock heal_if_needed || true
      fi
    else
      if [ -f "$FLAG_RUN" ]; then
        log "daemon auto-stop (vpn=$vpn_ok tether=$tether_ok)"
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
  (
    echo "duytai-vpnshare-daemon" >/dev/null
    daemon_loop
  ) &
  echo $! > "$DAEMON_PID"
  echo "OK daemon pid=$(cat "$DAEMON_PID")"
}

boot_try() {
  need_root
  ensure_state
  touch "$FLAG_AUTO"
  if ! auto_enabled; then
    log "boot: disabled"
    exit 0
  fi
  start_daemon
}

cmd="${1:-}"
[ "$#" -gt 0 ] && shift
case "$cmd" in
  start) with_lock do_start ;;
  stop) with_lock do_stop ;;
  clean) with_lock do_clean; stop_daemon ;;
  status) do_status "${1:-}" ;;
  diagnose) do_diagnose ;;
  heal) need_root; ensure_state; with_lock heal_if_needed; echo OK ;;
  wait-start) with_lock do_wait_start "${1:-60}" ;;
  daemon) start_daemon ;;
  daemon-stop) need_root; stop_daemon; echo OK ;;
  enable) need_root; ensure_state; rm -f "$FLAG_DISABLE"; touch "$FLAG_AUTO"; start_daemon; echo "zero-touch on" ;;
  disable) need_root; ensure_state; touch "$FLAG_DISABLE"; with_lock do_stop || true; echo "zero-touch off" ;;
  autostart-on) need_root; ensure_state; rm -f "$FLAG_DISABLE"; touch "$FLAG_AUTO"; echo on ;;
  autostart-off) need_root; ensure_state; touch "$FLAG_DISABLE"; echo off ;;
  boot) boot_try ;;
  version) echo "$VERSION" ;;
  *)
    echo "Duytai VPN Share $VERSION"
    echo "Usage: duytai-vpnshare {start|stop|status|diagnose|daemon|enable|disable|boot|version}"
    exit 1
    ;;
esac
