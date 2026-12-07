# Duytai VPN Share

App + Magisk module tối ưu **đúng chỗ VPN Hotspot không làm tốt** cho case anh: **v2flyNG / v2rayNG → share ra hotspot 1 chạm**.

> Học kiến trúc routing từ [Mygod/VPNHotspot](https://github.com/Mygod/VPNHotspot) (Apache-2.0). Không copy UI/OEM matrix khổng lồ — chỉ làm pipeline anh cần.

## VPN Hotspot làm được / không tối ưu với anh

| Việc | VPN Hotspot | Duytai VPN Share |
| :--- | :---: | :---: |
| Share VPN qua tether (root) | ✅ | ✅ |
| UI nhiều mode (framework / supplicant / repeater) | ✅ phức tạp | ❌ cố ý bỏ |
| **1 nút: đợi v2flyNG lên → tắt tether offload → share** | ❌ tay nhiều bước | ✅ |
| **Tự heal khi V2Ray reconnect / đổi `tun*`** | yếu | ✅ watchdog |
| **Boot sau Magisk: auto share nếu VPN đã up** | thủ công | ✅ `service.sh` |
| Monitor / block client theo MAC | ✅ | ❌ (phase 2) |
| Soft AP / repeater thay hotspot OEM | ✅ | ❌ dùng hotspot hệ thống |

## Yêu cầu

- Android 10+ (khuyến nghị), **Magisk / KernelSU root**
- v2flyNG (hoặc v2rayNG) dùng **VpnService** (`tun0` / `tun1`…)
- Hotspot Wi‑Fi hệ thống vẫn bật được (hoặc USB tethering)

## Cách dùng nhanh (không cần build app)

1. Zip folder `magisk/` → Magisk → Modules → Install from storage  
2. Reboot  
3. Bật **v2flyNG** (Connected)  
4. Bật **Hotspot** điện thoại  
5. Chạy:

```bash
su -c duytai-vpnshare start
# hoặc
su -c duytai-vpnshare status
su -c duytai-vpnshare stop
```

Watchdog tự sửa rule mỗi vài giây khi VPN reconnect.

## Build app (UI 1 nút) — trên máy có Android SDK

```bash
cd duytai-vpn-share
# cần Android SDK + JDK 17
./gradlew :app:assembleRelease
```

App chỉ gọi `su -c duytai-vpnshare …` + bật/tắt share; logic nặng nằm trong shell (dễ sửa trên máy root không cần rebuild).

## Kiến trúc

```
v2flyNG (tunX)  ←── ip rule / iptables MASQUERADE ←──  rndis0 / wlan1 / ap0 (tether)
                         ↑
              duytai-vpnshare (Magisk + watchdog)
```

## License

Apache-2.0 (cùng họ với VPN Hotspot). Ghi công Mygod/VPNHotspot trong docs.
