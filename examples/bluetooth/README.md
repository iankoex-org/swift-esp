# BLE advertising — Embedded Swift on ESP32-C6

Starts the shared Bluetooth controller and Bluedroid host through the
high-level `ESPBluetooth` API, then advertises as `Swift-ESP`. Scan with a BLE
app such as **nRF Connect** or **LightBlue** on your phone to see the device.

> iOS Settings → Bluetooth does not list generic BLE advertisers; use a BLE
> scanner app to verify the advertisement. For a generic GATT server with
> connection, write and notification callbacks, use `ESPBluetooth`'s
> `BluetoothPeripheral` / `GATTService` / `GATTCharacteristic` API (see the
> `examples/bluetooth/ble_uart_service` example in `swift-esp-sdk-examples`).
> The earlier raw `ESPBluetooth` HID prototype (`examples/bluetooth_hid`) was
> removed when `ESPBluetooth` became the high-level module.

## Build, flash, monitor

```sh
cd examples/bluetooth
eim shell v6.1.1
idf.py set-target esp32c6
idf.py build flash monitor
```

Expected output:

```
I (...) ble: BLE starting advertising as Swift-ESP
I (...) ble: BLE advertising as Swift-ESP
```

`BluetoothAdvertiser.start()` waits for Bluedroid's
`ESP_GAP_BLE_ADV_START_COMPLETE_EVT` confirmation before returning, so the
second message confirms Bluedroid actually accepted the advertisement.

Uses `ESPBluetooth` (`BluetoothAdvertiser`) and `ESPCore`.
The controller lifecycle (NVS, controller init/enable, Bluedroid init/enable,
callback registration and teardown on `stop()`/`deinit`) is owned by the SDK.
`sdkconfig.defaults` enables BT, BLE and the Bluedroid host. See
[`USAGE.md`](../../USAGE.md) for prerequisites.
