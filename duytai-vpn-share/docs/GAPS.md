# Gaps vs Mygod/VPNHotspot — scope Duytai VPN Share

## Cố ý KHÔNG làm lại (tránh bẫy maintain)

1. Soft AP / Wi-Fi repeater / P2P group (phụ thuộc Wi-Fi HAL từng OEM).
2. Cài priv-app systemizer chỉ để sửa SSID hotspot.
3. Client MAC block UI đầy đủ.
4. Hỗ trợ “fake VPN” adblock apps — chỉ tối ưu **V2Ray VpnService thật**.

## Tối ưu đúng pain anh gặp

1. **Hotspot + VPN cùng lúc “mất mạng / không share được”**  
   → Tự `settings put global tether_offload_disabled 1` khi start; restore khi stop.
2. **Phải mở nhiều app / nhiều nút**  
   → Một lệnh / một nút: detect `tun*` của v2fly → detect iface tether → apply FORWARD + MASQUERADE.
3. **VPN reconnect là rule chết**  
   → Watchdog 3s: nếu `tun*` đổi hoặc mất rule → re-apply.
4. **Sau reboot quên bật lại**  
   → Magisk `service.sh` đợi VPN + tether rồi auto-start (opt-in file flag).

## Phase 2 (sau khi MVP ổn trên máy anh)

- Tile Quick Settings “VPN Share”
- Intent từ v2flyNG (nếu app hỗ trợ)
- Logcat panel trong app
- Whitelist chỉ USB tether hoặc chỉ Wi-Fi hotspot
