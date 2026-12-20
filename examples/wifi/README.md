# Wi-Fi scan — Embedded Swift on ESP32-C6

Scans for access points every five seconds through the high-level `ESPWiFi`
API (`WirelessScanner`, `WirelessAccessPoint`) and logs SSID, RSSI and primary
channel. No raw ESP-IDF Wi-Fi calls are used.

## Build, flash, monitor

```sh
cd examples/wifi
eim shell v6.1.1
idf.py set-target esp32c6
idf.py build flash monitor
```

Expected output:

```
I (...) wifi: scanning every 5s
I (...) wifi: found 7 access points
I (...) wifi: HomeNet  rssi=-47  ch=6
```

Uses `ESPWiFi` and `ESPCore`. The example project needs the IDF
components `esp_wifi`, `esp_event`, `esp_netif`, `nvs_flash` and `log`. See
[`USAGE.md`](../../USAGE.md) for prerequisites.
