import Foundation

/// Byte-level templates for the SDK bundle and the header probe.
public enum Templates {
    public static func findToolchain(expectedSwiftVersion: String) -> String {
        """
        # Sourced by the swift-esp SDK wrappers. Sets SWIFT_ESP_TC_BIN to a swift.org
        # toolchain's bin directory. Override with SWIFT_ESP_TOOLCHAIN_BIN if needed.
        SWIFT_ESP_REQUIRED_SWIFT='\(expectedSwiftVersion)'
        _swift_esp_ok() {
          [ -x "$1/swiftc" ] && [ -d "$1/../lib/swift/embedded" ] || return 1
          _v="$("$1/swiftc" -version 2>/dev/null | sed -n 's/.*Swift version \\([0-9][0-9.]*\\).*/\\1/p' | head -1)"
          [ "$_v" = "$SWIFT_ESP_REQUIRED_SWIFT" ]
        }
        _swift_esp_find() {
          if [ -n "${SWIFT_ESP_TOOLCHAIN_BIN:-}" ] && _swift_esp_ok "$SWIFT_ESP_TOOLCHAIN_BIN"; then
            SWIFT_ESP_TC_BIN="$SWIFT_ESP_TOOLCHAIN_BIN"; return 0
          fi
          _candidate="$(command -v swiftc 2>/dev/null || true)"
          if [ -n "$_candidate" ]; then
            _dir="$(CDPATH= cd -- "$(dirname -- "$_candidate")" 2>/dev/null && pwd -P)"
            if _swift_esp_ok "$_dir"; then SWIFT_ESP_TC_BIN="$_dir"; return 0; fi
          fi
          if command -v swiftly >/dev/null 2>&1; then
            _candidate="$(swiftly run which swiftc 2>/dev/null || true)"
            if [ -n "$_candidate" ]; then
              _dir="$(CDPATH= cd -- "$(dirname -- "$_candidate")" 2>/dev/null && pwd -P)"
              if _swift_esp_ok "$_dir"; then SWIFT_ESP_TC_BIN="$_dir"; return 0; fi
            fi
          fi
          for _dir in \\
              "$HOME/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin" \\
              /Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin \\
              "$HOME/Library/Developer/Toolchains"/*/usr/bin \\
              /Library/Developer/Toolchains/*/usr/bin \\
              /opt/swift/usr/bin \\
              "$HOME/.local/share/swiftly/toolchains"/*/usr/bin \\
              /usr/local/swift/usr/bin; do
            if _swift_esp_ok "$_dir"; then SWIFT_ESP_TC_BIN="$_dir"; return 0; fi
          done
          echo "error: this swift-esp SDK bundle requires Swift $SWIFT_ESP_REQUIRED_SWIFT." >&2
          echo "       Install it with: swiftly install $SWIFT_ESP_REQUIRED_SWIFT && swiftly use $SWIFT_ESP_REQUIRED_SWIFT" >&2
          echo "       Or set SWIFT_ESP_TOOLCHAIN_BIN=/path/to/xctoolchain/usr/bin" >&2
          return 1
        }
        _swift_esp_find || exit 1
        """
    }

    public static let swiftcWrapper = """
        #!/bin/sh
        self=$0
        case "$self" in */*) ;; *) self=$(command -v "$self" 2>/dev/null || printf '%s' "$self") ;; esac
        BIN_DIR=$(CDPATH= cd -- "$(dirname -- "$self")" && pwd -P)
        BUNDLE=$(CDPATH= cd -- "$BIN_DIR/.." && pwd -P)
        . "$BIN_DIR/_find-toolchain.sh"
        # Append bundle include paths: flags provided by the app (its build/config
        # sdkconfig.h) must take precedence over the bundle's generic defaults.
        set -- "$@" -Xcc -I"$BUNDLE/include"
        if [ -d "$BUNDLE/picolibc/include" ]; then
          set -- "$@" -Xcc -I"$BUNDLE/picolibc/include"
        fi
        if [ -d "$BUNDLE/bt/common/api/include/api" ]; then
          set -- "$@" -Xcc -I"$BUNDLE/bt/common/api/include/api"
        fi
        exec "$SWIFT_ESP_TC_BIN/swiftc" "$@"
        """

    public static let clangWrapper = """
        #!/bin/sh
        self=$0
        case "$self" in */*) ;; *) self=$(command -v "$self" 2>/dev/null || printf '%s' "$self") ;; esac
        BIN_DIR=$(CDPATH= cd -- "$(dirname -- "$self")" && pwd -P)
        BUNDLE=$(CDPATH= cd -- "$BIN_DIR/.." && pwd -P)
        . "$BIN_DIR/_find-toolchain.sh"
        set -- "$@" -I"$BUNDLE/include"
        if [ -d "$BUNDLE/picolibc/include" ]; then
          set -- "$@" -I"$BUNDLE/picolibc/include"
        fi
        if [ -d "$BUNDLE/bt/common/api/include/api" ]; then
          set -- "$@" -I"$BUNDLE/bt/common/api/include/api"
        fi
        exec "$SWIFT_ESP_TC_BIN/clang" "$@"
        """

    public static let clangPlusPlusWrapper = """
        #!/bin/sh
        self=$0
        case "$self" in */*) ;; *) self=$(command -v "$self" 2>/dev/null || printf '%s' "$self") ;; esac
        BIN_DIR=$(CDPATH= cd -- "$(dirname -- "$self")" && pwd -P)
        BUNDLE=$(CDPATH= cd -- "$BIN_DIR/.." && pwd -P)
        . "$BIN_DIR/_find-toolchain.sh"
        set -- "$@" -I"$BUNDLE/include"
        if [ -d "$BUNDLE/picolibc/include" ]; then
          set -- "$@" -I"$BUNDLE/picolibc/include"
        fi
        if [ -d "$BUNDLE/bt/common/api/include/api" ]; then
          set -- "$@" -I"$BUNDLE/bt/common/api/include/api"
        fi
        exec "$SWIFT_ESP_TC_BIN/clang++" "$@"
        """

    public static func swiftSDKJSON(triple: String) -> String {
        """
        {
          "schemaVersion": "4.0",
          "targetTriples": {
            "\(triple)": {
              "sdkRootPath": "sdk-root",
              "swiftResourcesPath": "swift-resources",
              "swiftStaticResourcesPath": "swift-resources",
              "includeSearchPaths": ["include"],
              "toolsetPaths": ["toolset.json"]
            }
          }
        }

        """
    }

    public static func toolsetJSON(flags: TargetFlags) -> String {
        """
        {
          "schemaVersion": "1.0",
          "rootPath": "bin",
          "swiftCompiler": {
            "path": "swiftc",
            "extraCLIOptions": [
              "-enable-experimental-feature", "Embedded",
              "-wmo",
              "-Xfrontend", "-function-sections",
              "-Xfrontend", "-enable-single-module-llvm-emission",
              "-Xcc", "-fno-pic",
              "-Xcc", "-fno-pie",
              "-Xcc", "-march=\(flags.march)",
              "-Xcc", "-mabi=\(flags.mabi)"
            ]
          },
          "cCompiler": {
            "path": "clang",
            "extraCLIOptions": ["-march=\(flags.march)", "-mabi=\(flags.mabi)", "-fno-pic", "-fno-pie"]
          },
          "cxxCompiler": {
            "path": "clang++",
            "extraCLIOptions": ["-march=\(flags.march)", "-mabi=\(flags.mabi)", "-fno-pic", "-fno-pie"]
          }
        }

        """
    }

    public static func artifactInfoJSON(name: String, supportedTriples: [String], version: String) -> String {
        let triples = supportedTriples.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
            {
              "schemaVersion": "1.0",
              "artifacts": {
                "\(name)": {
                  "version": "\(version)",
                  "type": "swiftSDK",
                  "variants": [
                    {
                      "path": "\(name)",
                      "supportedTriples": [\(triples)]
                    }
                  ]
                }
              }
            }

            """
    }

    public static let supportedHostTriples = [
        "arm64-apple-macosx",
        "x86_64-apple-macosx",
        "x86_64-unknown-linux-gnu",
        "aarch64-unknown-linux-gnu",
        "x86_64-unknown-linux-musl",
        "aarch64-unknown-linux-musl",
    ]

    public static func bundleInfoJSON(
        swiftVersion: String,
        idfVersion: String,
        target: String,
        triple: String,
        revision: String
    ) -> String {
        """
        {
          "schemaVersion": "1.0",
          "swiftVersion": "\(swiftVersion)",
          "idfVersion": "\(idfVersion)",
          "target": "\(target)",
          "triple": "\(triple)",
          "revision": "\(revision)"
        }

        """
    }

    public static func probePackage(repoPath: String) -> String {
        """
        // swift-tools-version: 6.3
        import PackageDescription

        let package = Package(
            name: "HeaderProbe",
            products: [.library(name: "Probe", type: .static, targets: ["Probe"])],
            dependencies: [.package(name: "swift-esp", path: "\(repoPath)")],
            targets: [
                .target(name: "Probe", dependencies: [
                    .product(name: "ESPIDF", package: "swift-esp"),
                    .product(name: "ESPGPIO", package: "swift-esp"),
                    .product(name: "ESPI2C", package: "swift-esp"),
                    .product(name: "ESPSPI", package: "swift-esp"),
                    .product(name: "ESPUART", package: "swift-esp"),
                    .product(name: "ESPLEDC", package: "swift-esp"),
                    .product(name: "ESPADC", package: "swift-esp"),
                    .product(name: "ESPWiFi", package: "swift-esp"),
                    .product(name: "ESPSockets", package: "swift-esp"),
                    .product(name: "ESPHTTP", package: "swift-esp"),
                    .product(name: "ESP802154", package: "swift-esp"),
                    .product(name: "ESPBluetooth", package: "swift-esp"),
                    .product(name: "ESPHID", package: "swift-esp"),
                    .product(name: "ESPCxx", package: "swift-esp"),
                    .product(name: "ESPCore", package: "swift-esp"),
                    .product(name: "ESPStorage", package: "swift-esp"),
                    .product(name: "ESPPeripherals", package: "swift-esp"),
                ])
            ]
        )

        """
    }

    public static let probeSource = """
        import ESPIDF
        import ESPGPIO
        import ESPI2C
        import ESPSPI
        import ESPUART
        import ESPLEDC
        import ESPADC
        import ESPWiFi
        import ESPSockets
        import ESPHTTP
        import ESP802154
        import ESPBluetooth
        import ESPHID
        import ESPCxx
        import ESPCore
        import ESPStorage
        import ESPPeripherals

        func probeAddressableLED(_ led: AddressableLED, color: RGBColor) throws {
            try led.setColor(color)
            try led.turnOff()
            led.stop()
        }

        func probeWirelessScanner(_ scanner: WirelessScanner) throws(EspError) -> [WirelessAccessPoint] {
            let accessPoints = try scanner.scan()
            for accessPoint in accessPoints {
                let _: String = accessPoint.ssid
                let _: Int = accessPoint.rssi
                let _: UInt8 = accessPoint.channel
                let _: WirelessAuthenticationMode = accessPoint.authenticationMode
                let _: String = accessPoint.authenticationMode.name
            }
            return accessPoints
        }

        func probeBluetoothPeer(_ peer: BluetoothPeerIdentifier) {
            let _: String = peer.address
            let _: [UInt8] = peer.bytes
        }

        func probeBluetoothWrite(_ peer: BluetoothPeerIdentifier, _ value: [UInt8]) {
            let _ = peer
            let _ = value
        }

        func probeBluetoothPeripheral(_ peripheral: BluetoothPeripheral) throws(EspError) {
            let serviceUUID = BluetoothUUID(value: 0x180F)
            let _: BluetoothUUID = BluetoothUUID.batteryService
            let _: String = serviceUUID.uuidString
            let _: [UInt8] = BluetoothPeerIdentifier(bytes: [1, 2, 3, 4, 5, 6])!.bytes
            let receiveCharacteristic = GATTCharacteristic(
                uuid: BluetoothUUID(value: 0x2A37),
                properties: [.write, .writeWithoutResponse]
            )
            let transmitCharacteristic = GATTCharacteristic(
                uuid: BluetoothUUID("6e400003-b5a3-f393-e0a9-e50e24dcca9e")!,
                properties: [.notify]
            )
            peripheral.onConnect(probeBluetoothPeer)
            peripheral.onDisconnect(probeBluetoothPeer)
            peripheral.onWrite(to: receiveCharacteristic.uuid, probeBluetoothWrite)
            try peripheral.addService(
                GATTService(
                    uuid: serviceUUID,
                    characteristics: [receiveCharacteristic, transmitCharacteristic]
                )
            )
            try peripheral.startAdvertising()
            try peripheral.notify(transmitCharacteristic.uuid, value: [0x01])
            peripheral.stop()

            let advertisement = BluetoothAdvertisement(name: "Probe", serviceUUIDs: [serviceUUID])
            let advertiser = try BluetoothAdvertiser(advertisement: advertisement)
            try advertiser.start()
            advertiser.stop()
        }

        // Touch one representative declaration from every public module. If a header
        // or one of its transitive includes is missing, the module build fails here.
        @_cdecl("app_main")
        func app_main() {
            let logger = Logger(label: "headers")
            logger.info("header probe")

            let _: esp_err_t = ESP_OK
            let _: gpio_num_t = gpio_num_t(8)
            let _ = rmt_tx_channel_config_t()
            let _ = rmt_bytes_encoder_config_t()
            let _ = i2c_master_bus_config_t()
            let _ = spi_bus_config_t()
            let _ = uart_config_t()
            let _ = ledc_timer_config_t()
            let _ = adc_oneshot_unit_init_cfg_t()
            let _ = shim_httpd_default_config()
            let _: sockaddr_in = sockaddr_in()
            let _: UInt16 = shim_htons(53)
            let _ = shim_ble_hid_set_device_name
            let _: esp_ieee802154_state_t = ESP_IEEE802154_RADIO_IDLE
            let _ = shim_usb_serial_jtag_driver_config_default()
            let _ = cxx_add(1, 2)
            let _ = shim_snprintf_int(nil, 0, "", 0)  // raw C shim via ESPIDF
            let _ = ESP.ticks(fromMilliseconds: 10)
            ESP.delay(microseconds: 10)
            let _: (Int32) -> EspError = { EspError(code: $0) }
            let _ = Nvs.self
            let _ = EspPartition.self
            let _ = EspPartitionInfo.self
            let _ = EspPartitionMapping.self
            let _ = RGBColor(red: 16, green: 16, blue: 16)
            let _ = RGBColor.off
            let _ = RGBColor.white
            let _: PeripheralError = .invalidPin(-1)
            let _: PeripheralError = .stopped
            let _: (Int) throws -> AddressableLED = { try AddressableLED(gpio: $0) }
            let _: (AddressableLED, RGBColor) throws -> Void = probeAddressableLED
            let _: WirelessAuthenticationMode = .wpa2Personal
            let _: WirelessAuthenticationMode = .unknown
            let _: (WirelessScanner) throws(EspError) -> [WirelessAccessPoint] = probeWirelessScanner
            let _ = WirelessScanner()
            let _: BluetoothAdvertisement = BluetoothAdvertisement(name: "Probe")
            let _: GATTCharacteristicProperties = [.write, .writeWithoutResponse, .notify]
            let _: (BluetoothUUID) -> BluetoothUUID? = { BluetoothUUID($0.uuidString) }
            let _: (BluetoothPeripheral) throws(EspError) -> Void = probeBluetoothPeripheral
            let _: (BluetoothAdvertiser) throws(EspError) -> Void = { try $0.start() }
        }

        """
}
