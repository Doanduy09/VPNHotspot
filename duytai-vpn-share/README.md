# Duytai VPN Share v0.2.0

Lớp tối ưu trên fork [Doanduy09/VPNHotspot](https://github.com/Doanduy09/VPNHotspot) (upstream [Mygod/VPNHotspot](https://github.com/Mygod/VPNHotspot), Apache-2.0).

**Mục tiêu:** làm **hoàn thiện** đúng pain v2flyNG — 1 chạm share VPN ra hotspot — không clone Soft AP / repeater OEM.

## A→Z trên máy root

1. Zip `magisk/` → Magisk → Modules → Install from storage → **Reboot**
2. Bật **v2flyNG** (Connected)
3. Bật **Hotspot** (hoặc USB tethering)
4. Một trong các cách:
   - App UI: **Bật share VPN** (bật sẵn “Chờ VPN + Hotspot”)
   - Quick Settings tile **VPN Share**
   - CLI: `su -c duytai-vpnshare wait-start`

```bash
su -c duytai-vpnshare status --json
su -c duytai-vpnshare stop
su -c duytai-vpnshare clean          # gỡ rule + restore tether_offload
su -c duytai-vpnshare autostart-on   # sau reboot tự chờ VPN+hotspot
```

## Đóng gói Magisk

```bash
cd duytai-vpn-share/magisk
zip -qr Duytai-VPNShare-Magisk-v0.2.0.zip .
```

Artifact sẵn: xem GitHub Release / `/opt/cursor/artifacts/Duytai-VPNShare-Magisk-v0.2.0.zip` khi build trên agent.

## Tối ưu so với chỉ dùng VPN Hotspot gốc

| | VPN Hotspot | Duytai VPN Share |
| :--- | :---: | :---: |
| Share VPN→tether | ✅ | ✅ |
| UI Soft AP / repeater / client MAC | ✅ | ❌ (dùng app gốc nếu cần) |
| 1 nút + chờ VPN/hotspot | ❌ | ✅ `wait-start` |
| Tắt `tether_offload` tự động | tay / setting | ✅ start/stop restore |
| Heal khi `tun*` đổi | yếu | ✅ watchdog 3s |
| Không nhầm `wlan0` STA | cẩn thận | ✅ loại `wlan0` |
| Chặn IPv6 client leak | tuỳ | ✅ REJECT v6 từ tether |
| Magisk boot autostart | ❌ | ✅ |
| QS Tile + FGS | — | ✅ |
| Clean có tag comment | daemon | ✅ `comment=duytai-vpnshare` |

## Build app companion (tuỳ chọn)

Cần Android SDK / JDK 17. Module Gradle riêng trong `duytai-vpn-share/` (không đụng `:mobile` upstream):

```bash
cd duytai-vpn-share
# gắn SDK rồi:
./gradlew :app:assembleRelease   # nếu đã có wrapper; hoặc mở bằng Android Studio
```

Không có SDK trên CI agent → dùng Magisk CLI là đường chính.

## Cleanup / an toàn

- `stop` / `clean` / gỡ Magisk module (`uninstall.sh`) đều gỡ chain + restore `tether_offload_disabled` + IPv6 forward.
- Không ghi persistent ngoài flag autostart trong `/data/adb/duytai-vpnshare/`.

## License

Apache-2.0. Ghi công Mygod/VPNHotspot.
