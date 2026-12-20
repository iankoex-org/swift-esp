# swift-esp

Swift SDK toolchain and bindings for ESP32 RISC-V firmware.

For development on esp32 devices: see [USAGE.md](USAGE.md). This README covers the SDK itself:
building bundles, the module layout, and the development checks.

> **Supported toolchain:** during development swift-esp supports the **latest
> Swift release (currently 6.4.4) and the latest ESP-IDF (currently 6.1.1)** only.
> Bundles refuse to run under any other Swift version.

## Components

| Path | Purpose |
|---|---|
| `sdk/swift-esp` | Launcher for the Swift host tooling |
| `sdk/tooling/` | Host-only Swift package: `bundle`, `includes`, `check-headers`, `doctor`, `init` |
| `sdk/VERSION` | Single source of truth for the bundle/release revision |
| `cmake/swift-esp.cmake` | Shared ESP-IDF CMake integration (discovers the installed bundle) |
| `templates/espidf-project/` | App scaffold used by USAGE.md and `swift-esp init` |
| `Sources/CESP*` | Raw C targets over ESP-IDF headers (`CESPIDF`, `CESPRMT`, `CESPWiFi`, ...) |
| `Sources/CESPShims` | C shims for macros and variadic functions |
| `Sources/ESP*` | Swift modules owning the natural `ESP*` names; raw C targets stay internal, legacy raw re-export modules remain for low-level/header-probe use, and `ESPIDF` is the optional raw escape hatch |
| `Sources/ESPCore` | Core support: `Logger`, `EspError`/`espCall`, `ESP.delay`, `ESP.Mutex`, `ESP.Signal` |
| `Sources/ESPStorage` | High-level storage APIs (`Nvs`, `NvsHandle`, `EspPartition`, `EspPartitionInfo`, `EspPartitionMapping`) |
| `Sources/ESPPeripherals` | High-level peripheral APIs (`AddressableLED`, `RGBColor`, `PeripheralError`) |
| `Sources/ESPWiFi` | High-level Wi-Fi APIs (`WirelessScanner`, `WirelessAccessPoint`, `WirelessAuthenticationMode`) |
| `Sources/ESPBluetooth` | High-level Bluetooth LE APIs (`BluetoothAdvertiser`, `BluetoothAdvertisement`, `BluetoothPeripheral`, `GATTService`, `GATTCharacteristic`, `BluetoothUUID`, `BluetoothPeerIdentifier`) |

## Bundle

`sdk/swift-esp bundle` produces `swift-<swift>_<target>-idf<idf>-<rev>.tar.gz` containing:

- ESP-IDF and C-library headers under `include/` and `picolibc/`
- the GCC sysroot under `sdk-root/`
- the Embedded Swift stdlib and clang builtins under `swift-resources/`
- POSIX-shell wrappers in `bin/` that find the host toolchain (exact Swift
  version checked) and inject bundle-relative include paths
- `swift-esp-bundle.json` (Swift/IDF/target/revision metadata) and
  `header-manifest.txt` (header provenance)

The bundle contains no symlinks and no absolute build-machine paths.
`swift-esp bundle` fails if either appears, or if two ESP-IDF directories
provide the same header name with different contents. `toolset.json` uses
relative paths; `sdk-root`, headers and resources are copied into the bundle.

Bluetooth keeps its original directory layout because `esp_bt.h` uses a
relative include into `controller/<target>/`; the wrapper adds the matching
search root.

## Build the SDK

Prerequisites:

- swift.org toolchain 6.4.4 (Xcode's toolchain has no riscv32 backend)
- ESP-IDF v6.1.1 installed with EIM: `eim install -i v6.1.1 -t esp32c6`, then
  `eim select v6.1.1`
- Python 3.10+

```sh
sdk/swift-esp bundle --target esp32c6
swift sdk install sdk/build/swift-6.4.4_esp32c6-idf6.1.1-0.1.2.tar.gz
swift sdk list
```

Other RISC-V targets use the same command with `--target esp32c3`, `esp32h2`,
etc. Xtensa targets are rejected. Use `--swiftc` when multiple toolchains are
installed, and `--revision` to override `sdk/VERSION`.

Check the host setup with:

```sh
sdk/swift-esp doctor
```

Bundles are target-specific because `-march`, `-mabi`, the IDF headers and the
Embedded stdlib slice differ per chip. The compiler itself is resolved from
the host toolchain at build time.

## Develop

Build the package against an installed bundle:

```sh
swift build -c release --swift-sdk swift-6.4.4_esp32c6-idf6.1.1-0.1.2 --build-system native
```

Run the host tooling tests and the header/module probe:

```sh
swift test --package-path sdk/tooling --build-system native
sdk/swift-esp check-headers
```

Create a new project scaffold from the template:

```sh
sdk/swift-esp init my-app
```

The template and examples include the shared `cmake/swift-esp.cmake`, which
discovers the installed bundle for the current Swift toolchain and target
(`SWIFT_SDK_ID` overrides it).

Build the examples against the installed bundle:

```sh
eim shell v6.1.1
(cd examples/blink && idf.py set-target esp32c6 && idf.py build)
(cd examples/wifi && idf.py set-target esp32c6 && idf.py build)
(cd examples/bluetooth && idf.py set-target esp32c6 && idf.py build)
```

`sdk/swift-esp bundle` and `sdk/swift-esp includes` use the EIM-selected ESP-IDF
by default; pass `--eim-idf NAME` to use another installed version, or
`--idf-path DIR` for a custom checkout.

The examples use a local path dependency for development. The app template in
`templates/espidf-project` uses the Git URL.

## Module layout

C targets use `C` + `ESP` + component (`CESPIDF`, `CESPGPIO`, `CESPWiFi`,
`CESPBluetooth`) and are internal implementation details. High-level Swift
modules own the natural `ESP` + component name (`ESPWiFi`, `ESPBluetooth`,
`ESPPeripherals`, `ESPStorage`) and are what applications and examples
import. The SDK has no external users and no backward-compatibility obligation,
so there are no parallel raw re-export modules for high-level domains: the
high-level `ESPWiFi` and `ESPBluetooth` modules replace the old raw re-exports
of the same names. Remaining raw re-export modules (`ESPGPIO`, `ESPI2C`, ...)
are legacy helpers kept for the header probe and low-level use, not for
examples; truly low-level code uses the C headers directly, and `ESPIDF`
remains the optional advanced escape hatch.

To add or extend a high-level feature:

1. Add the IDF headers to the relevant `Sources/CESP*/include/CESP*.h`.
2. Add any missing components to `IncludeCollector` in
   `sdk/tooling/Sources/ESPSDKCore/IncludeCollector.swift`.
3. Add or update the high-level Swift module in `Sources/ESP*/` (it may import
   C targets and utility modules internally, but must not `@_exported import
   CESP*`).
4. Register the target, Swift product and probe import in `Package.swift` and
   `sdk/swift-esp check-headers`.
5. Rebuild and reinstall the bundle if the header set changed.

Core support lives in `Sources/ESPCore/` and storage wrappers in
`Sources/ESPStorage/` as ordinary source files. Add or change them there
directly; nothing is generated at build time.

High-level APIs that examples use directly live in modules such as
`Sources/ESPPeripherals/` (`AddressableLED`, `RGBColor`, `PeripheralError`),
`Sources/ESPWiFi/` (`WirelessScanner`, `WirelessAccessPoint`,
`WirelessAuthenticationMode`), `Sources/ESPStorage/` (`Nvs`, `EspPartition`)
and `Sources/ESPBluetooth/`
(`BluetoothAdvertiser`, `BluetoothAdvertisement`, `BluetoothPeripheral`,
`GATTService`, `GATTCharacteristic`, `GATTCharacteristicProperties`,
`BluetoothUUID`, `BluetoothPeerIdentifier`). Their public APIs use Swift types
so raw C names do not leak into example code. `ESPWiFi` owns the shared Wi-Fi
driver/netif/event-loop/NVS stack through a reference-counted lease;
`ESPBluetooth` owns the shared Bluetooth controller/Bluedroid host/NVS stack
through a reference-counted lease. See `docs/sdk-api-guidelines.md`.

## CI and releases

`.github/workflows/build-sdk.yml` builds the `esp32c6` and `esp32c3` bundles on
Blacksmith Ubuntu runners, verifies portability, builds the package, the header
probe and all examples with size budgets, and uploads the tarballs. The
Ubuntu-built `esp32c6` bundle is also installed and tested on a Blacksmith
macOS 27 runner. Pushing a version tag (for example `0.1.2`) publishes the
Ubuntu-built bundles as GitHub release assets. Tags are plain SwiftPM versions
(no `v` or `sdk-v` prefix), so one tag names both the package release and its
SDK bundles.

Install a published bundle locally:

```sh
curl -LO https://github.com/iankoex-org/swift-esp/releases/download/0.1.2/swift-6.4.4_esp32c6-idf6.1.1-0.1.2.tar.gz
swift sdk install ./swift-6.4.4_esp32c6-idf6.1.1-0.1.2.tar.gz
```

Remote installs require `--checksum`.

## Known limitations

- `--build-system native` is required for ELF static libraries; SwiftPM marks
  it deprecated.
- RISC-V only. Xtensa targets need a Swift toolchain with an Xtensa backend.
- Function-like macros and variadic functions need shims. C++ needs an
  `extern "C"` bridge. Some mbedtls port-internal headers are unavailable.
- `EmbeddedPlatformPOSIX` is unavailable on bare-metal.
- A bundle is tied to the exact Swift release (6.4.4) and ESP-IDF version
  (6.1.1) that produced it; only the latest supported versions are accepted.

Expected build warning: SwiftPM deprecates `--build-system native`. Regenerate
a stale example `sdkconfig` if ESP-IDF reports component-validation warnings.

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
