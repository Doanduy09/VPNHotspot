# Duytai VPN Share v0.3.2 — zero-touch (Samsung / KernelSU)

## Cài

1. KernelSU → Modules → gỡ bản cũ → cài `Duytai-VPNShare-Magisk-v0.3.2.zip`
2. **Reboot**
3. Bật **v2flyNG** (Connected) → bật **Hotspot** → máy khách thử net

## Nếu vẫn không ra net

Trên PC (USB debugging), **bật sẵn VPN + Hotspot**, rồi:

```bat
adb shell su -c "duytai-vpnshare version"
adb shell su -c "duytai-vpnshare start"
adb shell su -c "duytai-vpnshare diagnose"
```

Dán nguyên output `diagnose` (quan trọng).

Trong v2flyNG: bật **Allow connections from the LAN** nếu có.

## Fix 0.3.2

- Policy routing `ip rule iif SoftAP → table VPN` (máy khách có WiFi nhưng không internet)
- DNS DNAT → 1.1.1.1 qua VPN
- Samsung swlan0 + dumpsys tethering
- iptables-legacy + ndc ipfwd/nat
