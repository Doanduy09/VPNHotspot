# Duytai VPN Share v0.3.1 — zero-touch (Samsung / KernelSU)

## Cài

1. KernelSU / Magisk → Modules → cài `Duytai-VPNShare-Magisk-v0.3.1.zip`
2. **Reboot**
3. Bật **v2flyNG** + **Hotspot** → tự share

## Nếu vẫn không ra net

Trên PC (USB debugging):

```bat
adb shell su -c "duytai-vpnshare diagnose"
adb shell su -c "duytai-vpnshare start"
adb shell su -c "duytai-vpnshare status --json"
```

Gửi output `diagnose` để sửa tiếp.

## Fix trong 0.3.1

- Samsung SoftAP `swlan0`
- `ndc ipfwd` + `ndc nat enable`
- `iptables-legacy` ưu tiên
- KernelSU `boot-completed.sh`
- Lệnh `diagnose`
