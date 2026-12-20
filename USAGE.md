# Using swift-esp

Build ESP32 firmware in Embedded Swift against ESP-IDF. This guide assumes a
clean host and uses the prebuilt SDK bundles from GitHub release assets.

> **Supported toolchain:** during development only the **latest Swift
> (6.4.4) and latest ESP-IDF (6.1.1)** are supported. The SDK bundle verifies
> the Swift version and fails with a clear message on a mismatch.

Do not run `sdk/swift-esp bundle` for app development. Install the prebuilt SDK and
add the Git dependency; clone the repository only to copy the project template
or examples, or run `swift-esp init` from a checkout.

## 1. Host prerequisites

macOS:

```sh
xcode-select --install
# Install Homebrew from https://brew.sh if needed.
brew install cmake ninja python swiftly
```

Linux (Ubuntu/Debian):

```sh
sudo apt-get update
sudo apt-get install -y git wget flex bison gperf cmake ninja-build ccache \
    python3 python3-pip python3-venv libffi-dev libssl-dev dfu-util libusb-1.0-0
```

Install Swift 6.4.4. On macOS:

```sh
swiftly install 6.4.4
swiftly use 6.4.4
swift --version
```

On Linux, install Swiftly, then Swift 6.4.4:

```sh
curl -O https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz
tar zxf swiftly-$(uname -m).tar.gz
./swiftly init
swiftly install 6.4.4
swiftly use 6.4.4
swift --version
```

Published bundles are built with Swift 6.4.4.

## 2. ESP-IDF v6.1.1 (EIM)

Install ESP-IDF with the ESP-IDF Installation Manager (EIM).

macOS:

```sh
brew tap espressif/eim
brew install eim
```

Ubuntu/Debian:

```sh
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://dl.espressif.com/dl/eim/eim.gpg -o /etc/apt/keyrings/eim.gpg
sudo chmod 0644 /etc/apt/keyrings/eim.gpg
sudo curl -fsSL https://dl.espressif.com/dl/eim/eim.sources -o /etc/apt/sources.list.d/espressif.sources
sudo apt-get update
sudo apt-get install -y eim-cli
```

Then install the version this guide targets and make it active:

```sh
eim install -i v6.1.1 -t esp32c6
eim select v6.1.1
eim list
```

EIM installs ESP-IDF, the RISC-V toolchain, CMake, Ninja and a Python
environment under `~/.espressif`. Activate them per shell:

```sh
eim shell v6.1.1          # interactive shell with the environment active
eim run 'idf.py build'  # one-off command in that environment (version optional
                        # when it is the selected one)
```

## 3. Install the prebuilt SDK

Download the target bundle from the
[Releases](https://github.com/iankoex-org/swift-esp/releases) page:

```sh
# Tags are plain SwiftPM versions; 0.1.2 is the current release.
curl -LO "https://github.com/iankoex-org/swift-esp/releases/download/0.1.2/swift-6.4.4_esp32c6-idf6.1.1-0.1.2.tar.gz"
swift sdk install ./swift-6.4.4_esp32c6-idf6.1.1-0.1.2.tar.gz
swift sdk list
```

Installing directly from a URL requires a checksum:

```sh
swift sdk install <url> --checksum <sha256>
```

The bundle is self-contained. It requires the same Swift release (6.4.4) and
ESP-IDF version (6.1.1) that produced it; the wrapper scripts reject any other
Swift version. With multiple toolchains installed, set
`SWIFT_ESP_TOOLCHAIN_BIN=/path/to/xctoolchain/usr/bin`.

From a swift-esp checkout, verify the host setup (Swift, selected IDF, installed
bundle, SourceKit-LSP config):

```sh
sdk/swift-esp doctor
```

## 4. Create an app

From a swift-esp checkout, scaffold the project with `swift-esp init`:

```sh
sdk/swift-esp init my-app
cd my-app
```

Or copy the template manually (the clone is only for the template):

```sh
git clone --depth 1 https://github.com/iankoex-org/swift-esp.git
cp -R swift-esp/templates/espidf-project my-app
rm -rf swift-esp
cd my-app
```

The template is a complete ESP-IDF project:

```
my-app/
├── CMakeLists.txt
├── cmake/swift-esp.cmake
└── main/
    ├── CMakeLists.txt
    ├── Package.swift
    ├── .sourcekit-lsp/config.json
    └── Sources/App/App.swift
```

The template's `Package.swift` uses the Git dependency. If you already have an
ESP-IDF project, copy `templates/espidf-project/main/CMakeLists.txt` into its
`main` component and add the SwiftPM package.

## 5. Package.swift

```swift
// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "App",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "App", type: .static, targets: ["App"]),
    ],
    dependencies: [
        .package(name: "swift-esp", url: "https://github.com/iankoex-org/swift-esp.git", from: "0.1.2"),
    ],
    targets: [
        .target(name: "App", dependencies: [
            .product(name: "ESPCore", package: "swift-esp"),
        ]),
    ]
)
```

The template and the example above target the current SDK layout. The
published `0.1.2` release predates the high-level modules and `ESPStorage`; use
a local checkout / `branch: "main"` until the next release is tagged. The
library must be static; its name determines the archive (`libApp.a`). Add
`ESP*` products for the peripherals used; see [Modules](#8-modules).

## 6. Entry point

```swift
import ESPCore

@_cdecl("app_main")
func app_main() {
    let logger = Logger(label: "app")
    logger.info("boot")

    while true {
        ESP.delay(milliseconds: 1000)
    }
}
```

`app_main` is called by ESP-IDF. All firmware code must be reachable from it.
Embedded Swift has no Foundation or POSIX; use `ESPCore`, the high-level
modules and the C APIs. `Logger` works without NVS; initialize NVS through
`ESPStorage` (`try Nvs.initialize()`) only if your app or a driver stack needs
it.

## 7. ESP-IDF integration

The template's `main/CMakeLists.txt` includes the shared `cmake/swift-esp.cmake`
and calls `swift_esp_configure(${COMPONENT_LIB} ARCHIVE App)`. That helper:

- discovers the installed SDK bundle matching the current Swift toolchain and
  `IDF_TARGET` (override with `-DSWIFT_SDK_ID=<id>`);
- runs `swift build --package-path main -c release --swift-sdk "${SWIFT_SDK_ID}" --build-system native -Xcc -I"${CMAKE_BINARY_DIR}/config"`;
- strips `.swift_modhash`;
- links `.build/riscv32-none-none-eabi/release/libApp.a` and the Unicode tables
  archive from the installed bundle.

Adjust it when needed:

- `SWIFT_ARCHIVE` must match the package product name.
- `REQUIRES` must list the IDF components behind the `ESP*` modules:
  `log` for `ESPCore`, `nvs_flash` for `ESPStorage` (and for `ESPWiFi`/
  `ESPBluetooth`, which use NVS), `esp_wifi`/`esp_event`/`esp_netif` for
  `ESPWiFi`, `lwip` for `ESPSockets`, `esp_http_server` for `ESPHTTP`,
  `bt` for Bluetooth, the `esp_driver_*` component for a peripheral.
- Components whose symbols are not pulled automatically need
  `-Wl,--undefined=<symbol>` or a linker group. See `examples/wifi` and
  `examples/bluetooth`.

Passing `build/config` lets the Swift package see the project's `sdkconfig.h`.

## 8. Modules

C targets (`Sources/CESP*`) are internal implementation details. Applications
and examples import the Swift-facing modules, which own the natural `ESP*`
names:

| Import | Contents |
|---|---|
| `ESPWiFi` | High-level Wi-Fi (`WirelessScanner`, `WirelessAccessPoint`, `WirelessAuthenticationMode`) |
| `ESPPeripherals` | High-level peripherals (`AddressableLED`, `RGBColor`, `PeripheralError`) |
| `ESPCore` | Logging (`Logger`), errors (`EspError`, `espCall`), delay, tick conversion, `ESP.Mutex`, `ESP.Signal` |
| `ESPStorage` | High-level storage (`Nvs`, `NvsHandle`, `EspPartition`, `EspPartitionInfo`, `EspPartitionMapping`) |
| `ESPIDF` | Optional advanced raw escape hatch: core runtime, FreeRTOS, GPIO, RMT, I2C, SPI, UART, LEDC, ADC |
| `ESPGPIO`, `ESPI2C`, `ESPSPI`, `ESPUART`, `ESPLEDC`, `ESPADC`, `ESPSockets`, `ESPHTTP`, `ESP802154`, `ESPHID`, `ESPCxx` | Legacy raw re-export modules kept for the header probe; not for examples |
| `ESPBluetooth` | High-level Bluetooth LE (`BluetoothAdvertiser`, `BluetoothAdvertisement`, `BluetoothPeripheral`, `GATTService`, `GATTCharacteristic`, `GATTCharacteristicProperties`, `BluetoothUUID`, `BluetoothPeerIdentifier`) |

Add only the products the app uses. High-level modules keep the module graph
small and hide driver configuration behind plain Swift types without
re-exporting raw C names. The SDK has no external users and no
backward-compatibility obligation, so high-level modules own the natural names
(`ESPWiFi`, `ESPBluetooth`, `ESPPeripherals`, `ESPStorage`) with no
parallel raw re-export modules; truly low-level users use the C headers
directly or the optional `ESPIDF` escape hatch. `ESPPeripherals`, `ESPWiFi`
and `ESPBluetooth` are the Swift-facing layer for examples: they hide RMT/GPIO,
Wi-Fi driver/netif and Bluetooth controller/Bluedroid/GATT configuration
behind plain Swift types.

High-level addressable LED example:

```swift
import ESPPeripherals

let led = try AddressableLED(gpio: 8)
try led.setColor(RGBColor(red: 16, green: 16, blue: 16))
try led.turnOff()
led.stop()
```

High-level Wi-Fi scan example:

```swift
import ESPWiFi
import ESPCore

let logger = Logger(label: "Wireless")
let scanner = WirelessScanner()
let accessPoints = try scanner.scan()
for accessPoint in accessPoints {
    logger.info("\(accessPoint.ssid) rssi=\(accessPoint.rssi) channel=\(accessPoint.channel)")
}
```

`WirelessScanner` acquires the SDK-owned shared Wi-Fi driver for the scan and
stops it again when the last lease is released. The example project needs the
IDF components `esp_wifi`, `esp_event`, `esp_netif`, `nvs_flash` and `log` in
its component `REQUIRES`.

High-level Bluetooth LE GATT peripheral example:

```swift
import ESPBluetooth
import ESPCore

let logger = Logger(label: "Bluetooth")
guard let serviceUUID = BluetoothUUID("6e400001-b5a3-f393-e0a9-e50e24dcca9e"),
      let receiveUUID = BluetoothUUID("6e400002-b5a3-f393-e0a9-e50e24dcca9e"),
      let transmitUUID = BluetoothUUID("6e400003-b5a3-f393-e0a9-e50e24dcca9e") else {
    return
}

let peripheral = try BluetoothPeripheral(name: "Swift-ESP")
peripheral.onConnect { peer in logger.info("connected: \(peer.address)") }
peripheral.onWrite(to: receiveUUID) { _, data in
    try? peripheral.notify(transmitUUID, value: data)
}
try peripheral.addService(GATTService(uuid: serviceUUID, characteristics: [
    GATTCharacteristic(uuid: receiveUUID, properties: [.write, .writeWithoutResponse]),
    GATTCharacteristic(uuid: transmitUUID, properties: [.notify]),
]))
try peripheral.startAdvertising()
```

`BluetoothPeripheral` and `BluetoothAdvertiser` acquire the SDK-owned shared
Bluetooth controller/Bluedroid host (and NVS) through a reference-counted
lease; the last `stop()`/`deinit` disables Bluedroid, the controller and NVS.
Callbacks run on the Bluedroid task, never in an ISR. `notify(_:value:confirmationRequired:)`
is callback-safe and may be called from `onWrite`/`onConnect`/`onDisconnect`
(the snippet above uses `try? peripheral.notify(...)` in `onWrite`); it takes
only the peripheral's short state lock, calls Bluedroid outside that lock and
never waits on teardown. Do not call `stop()`, `addService(_:)` or
`startAdvertising()` from a callback. Only one legacy advertisement can be
active at a time. The example project needs the IDF components `bt`,
`nvs_flash` and `log` in its component `REQUIRES`, plus
`-Wl,--undefined=...` flags for the Bluedroid/GAP/GATTS/NVS entry points.

## 9. Peripheral example

Examples use the high-level Swift modules from section 8 (`ESPPeripherals`,
`ESPWiFi`, ...), not the legacy raw re-export modules such as `ESPGPIO`. Raw
`CESP*` targets stay internal; for advanced raw access, use the optional
`ESPIDF` escape hatch and the headers listed in `Sources/CESP*/include/`. Code
is added to the binary only when referenced.

## 10. Core support

`ESPCore` provides `Logger`, `EspError`/`espCall`, `ESP.delay`,
`ESP.Mutex`, `ESP.Signal`, and tick conversion. The raw C shims in `CESPShims`
stay internal and remain available through the `ESPIDF` escape hatch.

| API | Replaces |
|---|---|
| `ESP.delay(milliseconds:)` | `vTaskDelay(pdMS_TO_TICKS(ms))` |
| `ESP.delay(microseconds:)` | `esp_rom_delay_us(us)` |
| `ESP.ticks(fromMilliseconds:)`, `ESP.milliseconds(fromTicks:)` | `pdMS_TO_TICKS`, `pdTICKS_TO_MS` |
| `ESP.Mutex` / `ESP.Signal` | `xSemaphoreCreateMutex` / `CreateBinary`, `Take`, `Give` |

The internal C targets add `shim_wifi_init_config_default()` for
`WIFI_INIT_CONFIG_DEFAULT()` and
`shim_bt_controller_init_config_default()` for
`BT_CONTROLLER_INIT_CONFIG_DEFAULT()`.

Use `Logger` from `ESPCore` for ESP-IDF logging.
Add a C shim in `Sources/CESPShims/include/CESPShims.h` for other macros.

## 11. C++

Swift cannot import C++ declarations. Put C++ code behind an `extern "C"`
header and call it from Swift; `ESPCxx` is an example (`cxx_add(1, 2)`). For
app-specific C++, add a C++ target to the app package next to the Swift target.

## 12. Other targets

Download and install the bundle for the target:

```sh
curl -LO "https://github.com/iankoex-org/swift-esp/releases/download/0.1.2/swift-6.4.4_esp32c3-idf6.1.1-0.1.2.tar.gz"
swift sdk install ./swift-6.4.4_esp32c3-idf6.1.1-0.1.2.tar.gz
```

Set `.sourcekit-lsp/config.json` to `swift-6.4.4_esp32c3-idf6.1.1-0.1.2`, then run
`eim run 'idf.py set-target esp32c3' v6.1.1` (or the same command inside
`eim shell v6.1.1`). The CMake integration discovers the installed bundle for
the selected Swift toolchain and target.

## 13. Build, flash, monitor

```sh
eim shell v6.1.1
cd my-app
idf.py set-target esp32c6
idf.py build flash monitor
```

Without an interactive shell, run each step through EIM:

```sh
eim run 'idf.py set-target esp32c6' v6.1.1
eim run 'idf.py build flash monitor' v6.1.1
```

`Ctrl+]` exits the monitor. A standalone
`swift build -c release --swift-sdk swift-6.4.4_esp32c6-idf6.1.1-0.1.2 --build-system native`
only builds the static library.

## 14. Editors

`.sourcekit-lsp/config.json` selects the installed SDK ID. This template uses
`swift-6.4.4_esp32c6-idf6.1.1-0.1.2`; change it for another target. SourceKit-LSP clients
(VS Code, Neovim) type-check, index and hover against that target.

Xcode can open the package for editing and navigation only. It builds for My
Mac, does not consume the Swift SDK bundle, and cannot debug riscv targets.

## 15. Debugging

OpenOCD over the C6's built-in USB-Serial-JTAG, then LLDB:

```sh
eim run 'openocd -f board/esp32c6-builtin.cfg' v6.1.1
lldb build/<target>.elf
(lldb) gdb-remote localhost:3333
```

OpenOCD and its scripts come from the EIM tools directory (`$OPENOCD_SCRIPTS`).

## 16. Footprint

Headers and declarations cost zero bytes; only referenced code is linked.

Device: ESP32-C6, chip revision v0.2, 16 MB flash, 512 KB SRAM, 1 MB app
partition. `DIRAM` is the linker's 452 KB (442 KiB) DRAM/IRAM window; `IRAM` is
`.text` in that window, `DRAM` is `.data` + `.bss`.

| Image | Device | `.bin` | Flash code | IRAM | DRAM | DIRAM (used / 452 KB) |
|---|---|---:|---:|---:|---:|---:|
| Template app | ESP32-C6 | 189 KB | 143 KB | 39 KB | 12 KB | 51 KB (11%) |
| blink | ESP32-C6 | 207 KB | 157 KB | 42 KB | 12 KB | 54 KB (12%) |
| Wi-Fi scanner | ESP32-C6 | 963 KB | 846 KB | 101 KB | 39 KB | 140 KB (31%) |
| BLE advertiser | ESP32-C6 | 993 KB | 906 KB | 77 KB | 27 KB | 104 KB (23%) |

Exact `.bin` sizes: 189,088 / 207,520 / 962,928 / 993,248 bytes for the
template app and the SDK examples in this repository. Blink uses ~20% of a
1 MB app partition; Wi-Fi and BLE leave under 10% headroom. Use a larger
partition table for production.

## 17. Limitations

- `--build-system native` is required for ELF static libraries; SwiftPM marks
  it deprecated.
- RISC-V only. Xtensa targets need a Swift toolchain with an Xtensa backend.
- Function-like macros and variadic functions need shims. C++ needs an
  `extern "C"` bridge. Some mbedtls port-internal headers are not available.
- `EmbeddedPlatformPOSIX` is unavailable on bare-metal.
- The prebuilt Swift modules are compiler-version locked. A 6.4.x bundle is
  rejected by Swift 6.3; build a bundle with the matching Swift release.

Expected build warning: SwiftPM deprecates `--build-system native`, which is
required for ELF static libraries. Regenerate a stale `sdkconfig` if ESP-IDF
reports component-validation warnings.

## 18. Updating the SDK

Install a newer bundle by removing the old one first:

```sh
swift sdk remove swift-6.4.4_esp32c6-idf6.1.1-0.1.2
swift sdk install ./swift-6.4.4_esp32c6-idf6.1.1-0.1.2.tar.gz
eim run 'idf.py reconfigure' v6.1.1
```

`eim run 'idf.py reconfigure' v6.1.1` re-discovers the installed SDK bundle in the CMake integration.

If you switch Swift toolchains (for example after `swiftly use 6.4.4`), run
`idf.py fullclean` before rebuilding. CMake caches the resolved Swift toolchain
and `SWIFT_SDK_ID` in `build/`, so a stale cache fails with "No Swift SDK found
matching query" even though the right bundle is installed.
