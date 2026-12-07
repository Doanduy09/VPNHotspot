# Gaps vs Mygod/VPNHotspot — Duytai VPN Share v0.2

## Làm (hoàn thiện cho case v2flyNG)

1. One-tap / `wait-start` (chờ VPN + tether)
2. Auto `tether_offload_disabled=1` + restore
3. Watchdog heal khi `tun*` / tether iface đổi
4. Loại `wlan0` STA khỏi downstream
5. DNS ACCEPT + MASQUERADE trên VPN
6. Block IPv6 FORWARD từ tether (tránh leak dual-stack)
7. Magisk autostart + uninstall clean
8. QS Tile + foreground notification
9. `status --json` cho UI
10. Rule tagged `comment=duytai-vpnshare` → clean idempotent

## Không làm (tránh bẫy OEM)

- Soft AP / Wi-Fi repeater / P2P (dùng upstream VPN Hotspot)
- Client MAC allow/block UI
- priv-app systemizer / OVERRIDE_WIFI_CONFIG
- Fake-VPN adblock stacks

## Side effects (Clean)

| Mutation | On start | On stop/clean |
| :--- | :--- | :--- |
| `ip_forward=1` | set | left 1 (benign; tether may need it) |
| `rp_filter=0` all ifaces | set | not restored (common tether need) |
| `ipv6 conf.all.forwarding` | 0 + save prev | restore prev |
| `tether_offload_disabled` | 1 + save prev | restore prev |
| iptables filter/nat chains `DUYTAI_VPNSHARE*` | create | flush+delete |
| ip6tables REJECT on tether | create | flush+delete |
| watchdog pid | start | kill |
