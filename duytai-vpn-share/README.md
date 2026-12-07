# Duytai VPN Share v0.3.0 — zero-touch

Cài **một lần** vào **Magisk hoặc KernelSU** → reboot → dùng bình thường.

## Anh chỉ cần

1. Cài `Duytai-VPNShare-Magisk-v0.3.0.zip` trong Magisk / KernelSU → **Reboot**
2. Bật **v2flyNG** (Connected)
3. Bật **Hotspot** (hoặc USB tethering)

→ Module **tự share**. Không `adb shell`, không gõ `duytai-vpnshare`.

Máy kia nối Wi‑Fi hotspot của anh là đi qua V2Ray.

## Tắt / bật lại (hiếm khi cần)

```bash
su -c duytai-vpnshare disable   # tắt zero-touch
su -c duytai-vpnshare enable    # bật lại
su -c duytai-vpnshare status --json
```

## Tải

https://github.com/Doanduy09/VPNHotspot/releases

## Ghi chú

- Upstream Soft AP / block client: dùng app VPN Hotspot gốc trong repo.
- Zero-touch = daemon sau boot tự `start` khi có `tun*` + iface hotspot; mất một trong hai thì `stop`.
- Apache-2.0 — cảm ơn [Mygod/VPNHotspot](https://github.com/Mygod/VPNHotspot).
