#!/system/bin/sh
# Duytai VPN Share v0.3.2 — zero-touch VPN→tether (v2flyNG / KernelSU / Magisk / Samsung)
# Apache-2.0 — policy routing + NAT patterns from Mygod/VPNHotspot routing.md

set -eu

VERSION="0.3.2"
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
CHAIN_DNS="DUYTAI_VPNSHARE_DNS"
CHAIN6="DUYTAI_VPNSHARE6"
COMMENT="duytai-vpnshare"
WATCH_SEC="${WATCH_SEC:-2}"
DAEMON_SEC="${DAEMON_SEC:-2}"
# Match VPNHotspot routing.rs priorities (API 31+ base)
RULE_PRI_UP=20700
RULE_PRI_BLOCK=20900
# Dedicated fallback table (avoid clobbering Android iface tables)
ROUTE_TABLE=19851
DNS_UPSTREAM="${DNS_UPSTREAM:-1.1.1.1}"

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

pick_iptables() {
  if [ -x /system/bin/iptables-legacy ]; then
    echo /system/bin/iptables-legacy
  elif command -v iptables-legacy >/dev/null 2>&1; then
    command -v iptables-legacy
  elif [ -x /system/bin/iptables ]; then
    echo /system/bin/iptables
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

iface_ifindex() {
  if [ -r "/sys/class/net/$1/ifindex" ]; then
    cat "/sys/class/net/$1/ifindex"
    return 0
  fi
  ip -o link show "$1" 2>/dev/null | awk -F: '{print $1}' | tr -d ' '
}

iface_has_ipv4() {
  if command -v ip >/dev/null 2>&1; then
    ip -4 -o addr show dev "$1" 2>/dev/null | grep -q 'inet '
    return $?
  fi
  return 0
}

iface_subnet() {
  # e.g. 192.168.43.1/24 -> 192.168.43.0/24
  line=$(ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4}' | head -1)
  [ -n "$line" ] || return 1
  addr=${line%/*}
  pfx=${line#*/}
  IFS=. read -r a b c d <<EOF
$addr
EOF
  case "$pfx" in
    24) echo "$a.$b.$c.0/24" ;;
    16) echo "$a.$b.0.0/16" ;;
    8) echo "$a.0.0.0/8" ;;
    *) echo "$line" ;;
  esac
}

# VPN: ANY tun*/meta/wvpn (VpnService). Do not require main-table default.
find_vpn_iface() {
  for n in tun0 tun1 tun2 tun3 tun4 tun5 meta wvpn; do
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

is_excluded_iface() {
  case "$1" in
    ""|lo|wlan0|dummy*|rmnet*|ccmni*|ifb*|sit*|ip6tnl*|gre*|bond*|tun*|meta|wvpn|v4-*|clat*|ipsec*|wlan0*)
      return 0 ;;
  esac
  return 1
}

# Collect tether ifaces into $TETHER_OUT (avoid pipe subshell losing state)
TETHER_OUT=""
tether_add() {
  n="$1"
  is_excluded_iface "$n" && return 0
  iface_exists "$n" || return 0
  case " $TETHER_OUT " in
    *" $n "*) ;;
    *) TETHER_OUT="$TETHER_OUT $n" ;;
  esac
}

find_tether_from_dumpsys() {
  command -v dumpsys >/dev/null 2>&1 || return 0
  # Common lines: "Tethered interfaces: [swlan0]" / "ifaceName=swlan0"
  dumpsys tethering 2>/dev/null | tr '[],=' '    ' | while read -r line; do
    for w in $line; do
      case "$w" in
        swlan*|ap[0-9]*|wlan[1-9]*|p2p*|rndis*|usb*|ncm*|softap*|dualap*|eth0|bt-pan|bt_pan)
          echo "$w"
          ;;
      esac
    done
  done
}

find_tether_ifaces() {
  TETHER_OUT=""

  for name in swlan0 swlan1 ap0 ap1 softap0 soft_ap0 dualap0 \
              wlan1 wlan2 wlan3 p2p0 p2p-wlan0-0 p2p-p2p0-0 \
              rndis0 usb0 ncm0 eth0 bt-pan; do
    tether_add "$name"
  done

  for i in /sys/class/net/*; do
    n=$(basename "$i")
    case "$n" in
      swlan*|ap[0-9]*|softap*|soft_ap*|dualap*|p2p-*|p2p[0-9]*|rndis*|usb*|ncm*|wlan[1-9]*|bt-pan|bt_pan)
        tether_add "$n"
        ;;
    esac
  done

  # dumpsys hint (best-effort)
  for n in $(find_tether_from_dumpsys | sort -u); do
    tether_add "$n"
  done

  # Private AP gateway ranges on any non-excluded iface (here-doc keeps tether_add in this shell)
  if command -v ip >/dev/null 2>&1; then
    while read -r _ _num dev rest; do
      is_excluded_iface "$dev" && continue
      echo "$rest" | grep -Eq 'inet (192\.168\.(43|42|75|137|150|0|49|50|1)\.|10\.0\.0\.|172\.2[0-9]\.)' || continue
      tether_add "$dev"
    done <<EOF
$(ip -4 -o addr show 2>/dev/null || true)
EOF
  fi

  preferred=""
  others=""
  for n in $TETHER_OUT; do
    if iface_has_ipv4 "$n"; then
      preferred="$preferred $n"
    else
      others="$others $n"
    fi
  done
  # shellcheck disable=SC2086
  echo $preferred $others | xargs
}

disable_tether_offload() {
  prev=$(settings get global tether_offload_disabled 2>/dev/null || echo "")
  printf '%s' "$prev" > "$FLAG_OFFLOAD"
  settings put global tether_offload_disabled 1 2>/dev/null || true
  settings put global tether_dun_required 0 2>/dev/null || true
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
  echo 1 > /proc/sys/net/ipv4/conf/all/forwarding 2>/dev/null || true
  echo 1 > /proc/sys/net/ipv4/conf/default/forwarding 2>/dev/null || true
  for f in /proc/sys/net/ipv4/conf/*/rp_filter; do
    echo 0 > "$f" 2>/dev/null || true
  done
  for f in /proc/sys/net/ipv4/conf/*/forwarding; do
    echo 1 > "$f" 2>/dev/null || true
  done
  # Avoid "connected but no internet" via broken IPv6 on clients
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

ndc_enable_pair() {
  down="$1"
  up="$2"
  if command -v ndc >/dev/null 2>&1; then
    ndc ipfwd enable "duytai_${down}" 2>/dev/null || ndc ipfwd enable tethering 2>/dev/null || true
    ndc nat enable "$down" "$up" 0 2>/dev/null || true
    log "ndc: ipfwd+nat $down -> $up"
  fi
}

# VPNHotspot does NOT ndc nat disable (global key). Only disable our named ipfwd.
ndc_disable_pair() {
  down="$1"
  if command -v ndc >/dev/null 2>&1; then
    ndc ipfwd disable "duytai_${down}" 2>/dev/null || true
  fi
}

clear_policy_routing() {
  # Remove our rules by priority marker / table
  if command -v ip >/dev/null 2>&1; then
    # Delete any iif rules we may have added for known tethers
    if [ -f "$STATE_DIR/tether_ifaces" ]; then
      for t in $(cat "$STATE_DIR/tether_ifaces"); do
        ip rule del iif "$t" lookup "$ROUTE_TABLE" priority "$RULE_PRI_UP" 2>/dev/null || true
        # Also try Android iface-table form if we saved ifindex
        if [ -f "$STATE_DIR/vpn_ifindex" ]; then
          idx=$(cat "$STATE_DIR/vpn_ifindex")
          ip rule del iif "$t" lookup $((1000 + idx)) priority "$RULE_PRI_UP" 2>/dev/null || true
        fi
        ip rule del iif "$t" unreachable priority "$RULE_PRI_BLOCK" 2>/dev/null || true
      done
    fi
    ip route flush table "$ROUTE_TABLE" 2>/dev/null || true
  fi
}

apply_policy_routing() {
  vpn="$1"
  shift
  tethers="$*"
  idx=$(iface_ifindex "$vpn") || idx=""
  [ -n "$idx" ] && echo "$idx" > "$STATE_DIR/vpn_ifindex"

  # Fallback dedicated table: default via VPN tun device
  ip route replace default dev "$vpn" table "$ROUTE_TABLE" 2>/dev/null || \
    ip route add default dev "$vpn" table "$ROUTE_TABLE" 2>/dev/null || true

  for t in $tethers; do
    iface_exists "$t" || continue
    # Prefer Android per-iface table 1000+ifindex (netd VPN routes), plus our table
    if [ -n "$idx" ]; then
      atbl=$((1000 + idx))
      ip rule del iif "$t" lookup "$atbl" priority "$RULE_PRI_UP" 2>/dev/null || true
      ip rule add iif "$t" lookup "$atbl" priority "$RULE_PRI_UP" 2>/dev/null || \
        ip rule add from all iif "$t" lookup "$atbl" pref "$RULE_PRI_UP" 2>/dev/null || true
      log "ip rule iif $t lookup $atbl pri $RULE_PRI_UP"
    fi
    ip rule del iif "$t" lookup "$ROUTE_TABLE" priority $((RULE_PRI_UP + 1)) 2>/dev/null || true
    ip rule add iif "$t" lookup "$ROUTE_TABLE" priority $((RULE_PRI_UP + 1)) 2>/dev/null || true
    # Block escape to system default (cellular/wifi) if VPN tables miss
    ip rule del iif "$t" unreachable priority "$RULE_PRI_BLOCK" 2>/dev/null || true
    ip rule add iif "$t" unreachable priority "$RULE_PRI_BLOCK" 2>/dev/null || true
    log "ip rule iif $t lookup $ROUTE_TABLE + unreachable"
  done
}

flush_rules() {
  clear_policy_routing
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
  ipt -t nat -D PREROUTING -j "$CHAIN_DNS" 2>/dev/null || true
  ipt -t nat -F "$CHAIN_DNS" 2>/dev/null || true
  ipt -t nat -X "$CHAIN_DNS" 2>/dev/null || true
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

  log "apply ipt=$IPT_BIN vpn=$vpn tether=$tethers dns=$DNS_UPSTREAM"
  sysctl_prep
  flush_rules
  apply_policy_routing "$vpn" $tethers

  ipt -t filter -N "$CHAIN" 2>/dev/null || ipt -t filter -F "$CHAIN"
  ipt -t nat -N "$CHAIN_NAT" 2>/dev/null || ipt -t nat -F "$CHAIN_NAT"
  ipt -t nat -N "$CHAIN_DNS" 2>/dev/null || ipt -t nat -F "$CHAIN_DNS"
  ipt -t filter -C FORWARD -j "$CHAIN" 2>/dev/null || ipt -t filter -I FORWARD 1 -j "$CHAIN"
  ipt -t nat -C POSTROUTING -j "$CHAIN_NAT" 2>/dev/null || ipt -t nat -I POSTROUTING 1 -j "$CHAIN_NAT"
  ipt -t nat -C PREROUTING -j "$CHAIN_DNS" 2>/dev/null || ipt -t nat -I PREROUTING 1 -j "$CHAIN_DNS"

  # Soften OEM DROP policies for our path
  ipt -t filter -P FORWARD ACCEPT 2>/dev/null || true

  ipt6 -t filter -N "$CHAIN6" 2>/dev/null || ipt6 -t filter -F "$CHAIN6"
  ipt6 -t filter -C FORWARD -j "$CHAIN6" 2>/dev/null || ipt6 -t filter -I FORWARD 1 -j "$CHAIN6"

  for t in $tethers; do
    iface_exists "$t" || continue
    ndc_enable_pair "$t" "$vpn"
    subnet=$(iface_subnet "$t" 2>/dev/null || echo "")

    # Forward both directions
    ipt -t filter -I "$CHAIN" 1 -i "$t" -o "$vpn" -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -i "$vpn" -o "$t" -m state --state RELATED,ESTABLISHED -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -i "$t" -o "$vpn" -p udp --dport 53 -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -i "$t" -o "$vpn" -p tcp --dport 53 -j ACCEPT
    # Also accept any out from tether (policy routing pins VPN)
    ipt -t filter -I "$CHAIN" 1 -i "$t" -j ACCEPT
    ipt -t filter -I "$CHAIN" 1 -o "$t" -m state --state RELATED,ESTABLISHED -j ACCEPT

    # MASQUERADE out VPN (subnet-scoped when known)
    if [ -n "$subnet" ]; then
      ipt -t nat -A "$CHAIN_NAT" -s "$subnet" -o "$vpn" -j MASQUERADE
    fi
    ipt -t nat -A "$CHAIN_NAT" -o "$vpn" -j MASQUERADE
    ipt -t nat -A "$CHAIN_NAT" -s 192.168.0.0/16 -o "$vpn" -j MASQUERADE
    ipt -t nat -A "$CHAIN_NAT" -s 10.0.0.0/8 -o "$vpn" -j MASQUERADE

    # DNS: clients often use SoftAP gateway; redirect to public DNS via VPN
    ipt -t nat -A "$CHAIN_DNS" -i "$t" -p udp --dport 53 -j DNAT --to-destination "${DNS_UPSTREAM}:53"
    ipt -t nat -A "$CHAIN_DNS" -i "$t" -p tcp --dport 53 -j DNAT --to-destination "${DNS_UPSTREAM}:53"

    # Block IPv6 on tether path (broken v6 = "no internet" UI)
    ipt6 -t filter -A "$CHAIN6" -i "$t" -j REJECT --reject-with icmp6-adm-prohibited 2>/dev/null || true
    ipt6 -t filter -A "$CHAIN6" -o "$t" -j REJECT --reject-with icmp6-adm-prohibited 2>/dev/null || true
    for s6 in /proc/sys/net/ipv6/conf/"$t"/disable_ipv6; do
      [ -f "$s6" ] && echo 1 > "$s6" 2>/dev/null || true
    done

    log "forward OK $t <-> $vpn subnet=${subnet:-?}"
  done

  # Drop stale NAT mappings so new path takes effect
  if command -v conntrack >/dev/null 2>&1; then
    conntrack -F 2>/dev/null || true
  fi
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
  need=0
  [ "$vpn" != "$last" ] && need=1
  [ "$tethers" != "$last_t" ] && need=1
  ipt -t filter -L "$CHAIN" >/dev/null 2>&1 || need=1
  # Re-check policy rule still present
  first=$(echo "$tethers" | awk '{print $1}')
  if [ -n "$first" ] && command -v ip >/dev/null 2>&1; then
    ip rule show 2>/dev/null | grep -q "iif $first" || need=1
  fi
  if [ "$need" -eq 1 ]; then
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
    echo "ERR:NO_VPN — Bật v2flyNG (Connected) trước. ifaces=$(ls /sys/class/net 2>/dev/null | tr '\n' ' ')" >&2
    log "ERR NO_VPN"
    exit 2
  }
  tethers=$(find_tether_ifaces)
  if [ -z "$tethers" ]; then
    echo "ERR:NO_TETHER — Bật Hotspot trước. nets=$(ls /sys/class/net 2>/dev/null | tr '\n' ' ')" >&2
    log "ERR NO_TETHER nets=$(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"
    exit 3
  fi
  disable_tether_offload
  apply_rules "$vpn" $tethers
  echo "$vpn" > "$STATE_DIR/vpn_iface"
  echo "$tethers" > "$STATE_DIR/tether_ifaces"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$FLAG_RUN" 2>/dev/null || date +%s > "$FLAG_RUN"
  start_watchdog
  echo "OK version=$VERSION vpn=$vpn tether=$tethers ipt=$IPT_BIN table=$ROUTE_TABLE dns=$DNS_UPSTREAM"
  log "STARTED vpn=$vpn tether=$tethers"
}

do_stop() {
  need_root
  ensure_state
  stop_watchdog
  flush_rules
  restore_tether_offload
  restore_ipv6_forward
  rm -f "$FLAG_RUN" "$STATE_DIR/vpn_iface" "$STATE_DIR/tether_ifaces" "$STATE_DIR/vpn_ifindex"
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
  rm -f "$FLAG_RUN" "$STATE_DIR/vpn_iface" "$STATE_DIR/tether_ifaces" "$WATCH_PID" "$STATE_DIR/vpn_ifindex"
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
  rules=$(ip rule show 2>/dev/null | grep -E "iif|19851|$RULE_PRI_UP|$RULE_PRI_BLOCK" | tr '\n' ';' | head -c 200)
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
    echo "ip_rules=${rules:-none}"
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
  echo "--- ip rule (filter) ---"
  ip rule show 2>/dev/null | head -40 || true
  echo "--- table $ROUTE_TABLE ---"
  ip route show table "$ROUTE_TABLE" 2>/dev/null || true
  echo "--- dumpsys tethering (head) ---"
  dumpsys tethering 2>/dev/null | head -60 || true
  echo "--- detect ---"
  echo "vpn=$(find_vpn_iface 2>/dev/null || echo NONE)"
  echo "tether=$(find_tether_ifaces)"
  echo "--- iptables FORWARD head ---"
  ipt -t filter -L FORWARD -n -v 2>/dev/null | head -20 || true
  echo "--- iptables NAT ---"
  ipt -t nat -L "$CHAIN_NAT" -n -v 2>/dev/null | head -20 || true
  ipt -t nat -L "$CHAIN_DNS" -n -v 2>/dev/null | head -20 || true
  echo "--- module ---"
  ls -la /data/adb/modules/duytai-vpnshare/system/bin/duytai-vpnshare 2>/dev/null || echo "module binary missing"
  /system/bin/duytai-vpnshare version 2>/dev/null || true
  which duytai-vpnshare 2>/dev/null || true
  echo "--- status ---"
  do_status
  echo "--- last log ---"
  tail -40 "$LOG_FILE" 2>/dev/null || true
  echo "=== end ==="
}

do_wait_start() {
  need_root
  ensure_state
  timeout_s="${1:-90}"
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
  # Delay so SoftAP/VPN drivers come up on Samsung
  (
    sleep 25
    start_daemon
  ) &
  echo "OK boot scheduled"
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
  wait-start) do_wait_start "${1:-90}" ;;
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
