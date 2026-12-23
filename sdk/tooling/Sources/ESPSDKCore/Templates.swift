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
                    .product(name: "ESPNetwork", package: "swift-esp"),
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
        import ESPNetwork

        func probeAddressableLED(_ led: AddressableLED, color: RGBColor) throws {
            try led.setColor(color)
            try led.turnOff()
            led.stop()
        }

        func probeESPPeripherals(_ existing: AddressableLED) throws {
            existing.stop()
            let strip = try AddressableLEDStrip(gpio: 8, pixelCount: 24)
            let _: Int = strip.pixelCount
            try strip.setPixel(RGBColor(red: 1, green: 2, blue: 3), at: 0)
            try strip.setAll(.off)
            try strip.refresh()
            try strip.turnOff()
            strip.stop()
            let channel: PWMChannel = .channel0
            let _: [PWMChannel] = PWMChannel.allCases
            let resolution = PWMResolution.bits13
            let _: UInt32 = resolution.bits
            let _: UInt32 = resolution.maximumDuty
            let pwm = try PWMLED(channel: channel, gpio: 2, frequency: 4_000)
            let _: UInt32 = pwm.maximumDuty
            let _: UInt32 = pwm.pwmFrequency
            try pwm.setDuty(4096)
            try pwm.setBrightness(0.5)
            try pwm.startFade(toDuty: 0, milliseconds: 100)
            try pwm.startFade(toBrightness: 0.0, milliseconds: 100)
            try pwm.waitForFade(timeoutMilliseconds: 100)
            try pwm.fade(toDuty: 4096, milliseconds: 100)
            pwm.stop()
            let _: TimerCountDirection = .down
            let alarm = TimerAlarm(count: 1_000_000, reloadCount: 0, autoReload: true)
            let event = TimerAlarmEvent(countValue: 1, alarmValue: 2)
            let _: UInt64 = alarm.count
            let _: UInt64 = event.countValue
            let timer = try GeneralPurposeTimer(resolutionHz: 1_000_000)
            timer.onAlarm { _ in }
            try timer.setAlarm(alarm)
            try timer.clearAlarm()
            try timer.enable()
            try timer.start()
            try timer.stop()
            try timer.disable()
            try timer.setCount(100)
            let _: UInt64 = try timer.count()
            timer.close()
            let tsensor = try TemperatureSensor(minimumCelsius: 10, maximumCelsius: 50)
            try tsensor.setAbsoluteThreshold(highCelsius: 50, lowCelsius: -10)
            try tsensor.setDeltaThreshold(increaseCelsius: 1, decreaseCelsius: 1)
            try tsensor.onThreshold { _ in }
            try tsensor.enable()
            let _: Float = try tsensor.celsius()
            try tsensor.disable()
            tsensor.stop()
            let _: TemperatureThresholdCondition = .aboveHighThreshold
            let _: TemperatureThresholdCondition = .belowLowThreshold
            let _: TemperatureThresholdEvent = TemperatureThresholdEvent(celsiusValue: 1, condition: .aboveHighThreshold)
            let sdm = try SigmaDeltaChannel(gpio: 0)
            try sdm.setDensity(32)
            try sdm.startWaveform(samples: [0, 32, -32], intervalMicroseconds: 100)
            sdm.stopWaveform()
            sdm.stop()
            let std = try I2SChannel.standardDuplex(
                sampleRateHz: 16_000,
                dataBitWidth: .bits32,
                slotMode: .stereo,
                bclkPin: 2,
                wsPin: 3,
                dataOutPin: 4,
                dataInPin: 4,
                mclkPin: nil,
                mclkMultiple: .multiple256
            )
            let _: Bool = std.hasTransmitter
            let _: Bool = std.hasReceiver
            let _: Int = try std.preload([0x12, 0x34])
            try std.enableTransmit()
            let _: Int = try std.write([0x12, 0x34], timeoutMilliseconds: 100)
            try std.disableTransmit()
            try std.enableReceive()
            let _: [UInt8] = try std.read(maxLength: 4, timeoutMilliseconds: 100)
            try std.disableReceive()
            std.close()
            let tdm = try I2SChannel.tdmDuplex(
                sampleRateHz: 16_000,
                dataBitWidth: .bits32,
                slotMode: .stereo,
                slots: [0, 1, 2, 3],
                bclkPin: 2,
                wsPin: 3,
                dataOutPin: 4,
                dataInPin: 4,
                mclkMultiple: .multiple512
            )
            tdm.close()
            let pdm = try I2SChannel.pdmTransmitter(
                sampleRateHz: 16_000,
                clockPin: 2,
                dataOutPin: 4
            )
            pdm.close()
            let _: I2SDataBitWidth = .bits16
            let _: I2SSlotMode = .mono
            let _: I2SMCLKMultiple = .multiple512
            let uart = try UART(
                port: .zero,
                configuration: UARTConfiguration(baudRate: 115_200),
                receiveBufferSize: 2_048,
                transmitBufferSize: 0
            )
            let _: UARTPort = uart.port
            let _: [UARTPort] = UARTPort.allCases
            try uart.setPins(tx: 2, rx: 3, rts: nil, cts: nil)
            let _: Int = try uart.write([0x61])
            let _: [UInt8] = try uart.read(maxLength: 4, timeoutMilliseconds: 10)
            let session: UARTVFSSession = try uart.openVFSSession()
            let _: Bool = try session.waitForReadable(timeoutMilliseconds: 10)
            let _: UInt8 = try session.readByte()
            session.close()
            uart.stop()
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

        func probeWirelessHotspot() throws(EspError) {
            let hotspot = try WirelessHotspot(ssid: "Probe", password: "probe-password")
            hotspot.onEvent { event in
                switch event {
                case .clientConnected(let client):
                    let _: String = client.address
                    let _: Int = client.associationID
                case .clientDisconnected(let client, let reason):
                    let _: String = client.address
                    let _: Int = client.associationID
                    let _: Int = reason
                }
            }
            try hotspot.start()
            let _: Bool = hotspot.isRunning
            let _: String = hotspot.ssid
            let _: UInt8 = hotspot.channel
            let _: WirelessHotspotSecurity = hotspot.security
            hotspot.stop()
            let _: WirelessHotspotSecurity = .open
            let _: WirelessHotspotEvent = .clientConnected(
                WirelessClient(address: "00:00:00:00:00:00", associationID: 1)
            )
        }

        func probeStorage() throws {
            try Nvs.erase()
            try Nvs.erasePartition("nvs")
            let statistics: NvsStatistics = try Nvs.statistics()
            let _: Int = statistics.usedEntries
            let _: Int = statistics.freeEntries
            let _: Int = statistics.availableEntries
            let _: Int = statistics.totalEntries
            let _: Int = statistics.namespaceCount
            let _: [NvsEntryInfo] = try Nvs.entries(namespace: "storage", type: .any)
            let _: NvsValueType = .string
            let _: String = NvsValueType.uint32.name
            var handle = try Nvs.open("storage", readOnly: true)
            let _: String? = try handle.string("key")
            let _: Int32? = try handle.int32("key")
            let _: Int8? = try handle.int8("key")
            let _: UInt8? = try handle.uint8("key")
            let _: Int16? = try handle.int16("key")
            let _: UInt16? = try handle.uint16("key")
            let _: UInt32? = try handle.uint32("key")
            let _: Int64? = try handle.int64("key")
            let _: [UInt8]? = try handle.blob("key")
            try handle.set("key", to: "value")
            try handle.set("key", to: Int32(1))
            try handle.set("key", to: Int8(1))
            try handle.set("key", to: UInt8(1))
            try handle.set("key", to: Int16(1))
            try handle.set("key", to: UInt16(1))
            try handle.set("key", to: UInt32(1))
            try handle.set("key", to: Int64(1))
            try handle.set("key", to: UInt64(1))
            try handle.set("key", blob: [1, 2, 3])
            try handle.erase("key")
            try handle.commit()
            let _: [EspPartitionInfo] = try EspPartition.findAll(type: .data)
            let _: EspPartitionInfo? = try EspPartition.findFirst(type: .data, subtype: .nvs, label: nil)
            let _: UInt32 = EspPartition.flashSectorSize
            if let partition = try EspPartition.findFirst(type: .data, label: "storage") {
                let _: PartitionType = partition.type
                let _: PartitionSubtype = partition.subtype
                let _: UInt32 = partition.eraseSize
                let _: [UInt8] = try partition.read(offset: 0, length: 4)
                try partition.write(offset: 0, bytes: [1, 2])
                try partition.eraseRange(offset: 0, length: Int(partition.eraseSize))
                try partition.eraseAll()
                let mapping = try partition.mapReadOnly()
                let _: Int = mapping.count
                let _: UInt32 = mapping.baseAddress
                let _: [UInt8] = mapping.read(length: 4)
                let _: [UInt8] = mapping.read(offset: 0, length: 4)
                let _: PartitionType = .unknown
                let _: PartitionSubtype = .unknown
                let _: () -> Never = ESP.restart
            }
            let _: () -> Never = restartChip

            let _: FileSystemKind = .spiffs
            let _: FileSystemKind = .littlefs
            let _: FileSystemKind = .fat
            let filesystem = try FileSystem.mount(
                .spiffs, at: "/spiffs", partition: "storage",
                formatIfMountFailed: true, maxOpenFiles: 5
            )
            let info: FileSystemInfo = try filesystem.info()
            let _: Int = info.totalBytes
            let _: Int = info.usedBytes
            let _: Int = info.freeBytes
            try filesystem.check()
            let _: Bool = filesystem.exists("hello.txt")
            try filesystem.write("Hello World!", to: "hello.txt")
            try filesystem.write([1, 2, 3], to: "hello.txt", append: true)
            let _: [UInt8] = try filesystem.readBytes("hello.txt")
            let _: String = try filesystem.readString("hello.txt")
            let _: String = try filesystem.readLine("hello.txt")
            let metadata: FileMetadata = try filesystem.metadata(of: "hello.txt")
            let _: Int = metadata.size
            let _: Bool = metadata.isDirectory
            let _: Int64 = metadata.modified.unixSeconds
            let _: String = metadata.modified.date
            let _: String = metadata.modified.text
            try filesystem.rename("hello.txt", to: "foo.txt")
            try filesystem.createDirectory("dir")
            let entries: [DirectoryEntry] = try filesystem.entries()
            let _: String = entries.first?.name ?? ""
            let _: Bool = entries.first?.isDirectory ?? false
            try filesystem.synchronize("foo.txt")
            let _: String = try filesystem.md5(of: "foo.txt")
            try filesystem.remove("foo.txt")
            try filesystem.unmount()

            let littlefs = try FileSystem.mount(
                .littlefs, at: "/littlefs", partition: "storage",
                formatIfMountFailed: true, readOnly: false, maxOpenFiles: 5
            )
            try littlefs.unmount()

            let fatReadOnly = try FileSystem.mount(
                .fat, at: "/spiflash", partition: "storage",
                formatIfMountFailed: false, readOnly: true, maxOpenFiles: 4
            )
            try fatReadOnly.unmount()

            let fatReadWrite = try FileSystem.mount(
                .fat, at: "/fat", formatIfMountFailed: true, maxOpenFiles: 4
            )
            try fatReadWrite.unmount()

            let stack = try WearLevelledBlockDevice(partition: "storage")
            let _: BlockDeviceGeometry = stack.partitionGeometry
            let _: BlockDeviceGeometry = stack.geometry
            let _: UInt64 = stack.geometry.diskSize
            let _: UInt32 = stack.geometry.eraseSize
            let mounted = try stack.mountFat(
                at: "/spiflash", formatIfMountFailed: true, maxOpenFiles: 4
            )
            try mounted.unmount()
            try stack.release()
        }

        func probeNetwork() throws(EspError) {
            let address = IPv4Address("192.168.4.1")!
            let _: [UInt8] = address.octets
            let _: String = address.text
            let _ = IPv4Address(octets: [192, 168, 4, 1])
            let _: HTTPMethod = .get
            let hotspot = try WirelessHotspot(ssid: "Probe", password: "probe-password")
            let _: IPv4Address? = hotspot.ipv4Address
            let server = try HTTPServer(port: 80, maxOpenSockets: 7, purgeLeastRecentlyUsed: true)
            try server.start()
            try server.register(uri: "/", method: .get) { request, response throws(EspError) in
                let _: HTTPMethod = request.method
                let _: String = request.uri
                let _: Int = request.contentLength
                try response.setStatus("303 See Other")
                try response.setContentType("text/html")
                try response.setHeader(name: "Location", value: "/")
                try response.send("ok")
            }
            try server.registerNotFound { _, response throws(EspError) in
                try response.send("not found")
            }
            server.stop()
            let dns = try DNSRedirectServer(
                address: address,
                port: 53,
                logger: Logger(label: "probe")
            )
            try dns.start()
            dns.stop()
            let _: IPv4Address = dns.address
            let _: UInt16 = dns.port
            let _: () throws(EspError) -> IPv4Address = { try hotspot.enableDHCPCaptivePortal() }
            hotspot.stop()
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

            let beaconAdvertisement = BluetoothAdvertisement(
                name: "ProbeBeacon",
                mode: .scannable,
                rawAdvertisingData: [0x02, 0x01, 0x06],
                rawScanResponseData: [0x03, 0x09, 0x41, 0x42]
            )
            let _: BluetoothAdvertisingMode = beaconAdvertisement.mode
            let _: [UInt8]? = beaconAdvertisement.rawAdvertisingData
            let _: [UInt8]? = beaconAdvertisement.rawScanResponseData
            let beacon = try BluetoothAdvertiser(advertisement: beaconAdvertisement)
            try beacon.start()
            beacon.stop()
            let _: BluetoothAdvertisingMode = .nonConnectable

            let extendedSet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .nonConnectableNonScannable,
                    intervalMilliseconds: 30,
                    primaryPHY: .oneM,
                    secondaryPHY: .twoM,
                    sid: 0
                ),
                advertisingData: [0x02, 0x01, 0x06],
                periodicParameters: BluetoothPeriodicAdvertisingParameters(
                    intervalMilliseconds: 80
                ),
                periodicData: [0x02, 0x01, 0x06],
                usesStaticRandomAddress: true
            )
            let _: BluetoothAdvertisingPHY = extendedSet.parameters.primaryPHY
            let _: BluetoothAdvertisingPHY = extendedSet.parameters.secondaryPHY
            let _: BluetoothExtendedAdvertisingProperties = extendedSet.parameters.properties
            let _: [UInt8]? = extendedSet.scanResponseData
            let _: BluetoothPeriodicAdvertisingParameters? = extendedSet.periodicParameters
            let _: [UInt8]? = extendedSet.periodicData
            let _: Bool = extendedSet.usesStaticRandomAddress
            let periodicWithPower = BluetoothPeriodicAdvertisingParameters(
                intervalMilliseconds: 8,
                includesTransmitPower: true
            )
            let _: Bool = periodicWithPower.includesTransmitPower
            let _: UInt32 = periodicWithPower.intervalMilliseconds
            let connectableSet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .connectable,
                    intervalMilliseconds: 20,
                    primaryPHY: .oneM,
                    secondaryPHY: .twoM,
                    sid: 15
                ),
                advertisingData: Array(repeating: 0x00, count: 255),
                periodicParameters: periodicWithPower,
                periodicData: [0x02, 0x01, 0x06],
                usesStaticRandomAddress: false
            )
            let scannableSet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .scannable,
                    intervalMilliseconds: 40,
                    primaryPHY: .coded,
                    secondaryPHY: .coded,
                    sid: 1
                ),
                advertisingData: [],
                scanResponseData: [0x02, 0x01, 0x06]
            )
            let legacySet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .legacyConnectable,
                    intervalMilliseconds: 43,
                    primaryPHY: .oneM,
                    secondaryPHY: .oneM,
                    sid: 2
                ),
                advertisingData: [0x02, 0x01, 0x06]
            )
            let legacyScannableSet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .legacyScannable,
                    intervalMilliseconds: 30,
                    primaryPHY: .oneM,
                    secondaryPHY: .oneM,
                    sid: 4
                ),
                advertisingData: [0x02, 0x01, 0x06],
                usesStaticRandomAddress: true
            )
            let legacyNonConnectableSet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .legacyNonConnectable,
                    intervalMilliseconds: 30,
                    primaryPHY: .oneM,
                    secondaryPHY: .oneM,
                    sid: 5
                ),
                advertisingData: [0x02, 0x01, 0x06],
                usesStaticRandomAddress: true
            )
            let broadcastSet = BluetoothExtendedAdvertisingSet(
                parameters: BluetoothExtendedAdvertisingParameters(
                    properties: .nonConnectableNonScannable,
                    intervalMilliseconds: 30,
                    primaryPHY: .coded,
                    secondaryPHY: .twoM,
                    sid: 3
                ),
                advertisingData: [0x02, 0x01, 0x06]
            )
            let _: BluetoothAdvertisingPHY = .oneM
            let _: BluetoothAdvertisingPHY = .twoM
            let _: BluetoothAdvertisingPHY = .coded
            let _: BluetoothExtendedAdvertisingProperties = .nonConnectableNonScannable
            let _: BluetoothExtendedAdvertisingProperties = .connectable
            let _: BluetoothExtendedAdvertisingProperties = .scannable
            let _: BluetoothExtendedAdvertisingProperties = .legacyConnectable
            let _: BluetoothExtendedAdvertisingProperties = .legacyScannable
            let _: BluetoothExtendedAdvertisingProperties = .legacyNonConnectable
            let _: [UInt8] = connectableSet.advertisingData
            let _: BluetoothExtendedAdvertisingParameters = connectableSet.parameters
            let _: UInt32 = connectableSet.parameters.intervalMilliseconds
            let _: UInt8 = connectableSet.parameters.sid
            let _: Bool = connectableSet.usesStaticRandomAddress
            let extendedAdvertiser = try BluetoothExtendedAdvertiser(sets: [
                extendedSet,
                connectableSet,
                scannableSet,
                legacySet,
                broadcastSet,
                legacyScannableSet,
                legacyNonConnectableSet,
            ])
            try extendedAdvertiser.start()
            extendedAdvertiser.stop()
        }


        func probeSystemCore() throws {
            Logger.setDefaultLevel(.info)
            Logger.setLevel(.debug, forLabel: "probe")
            let _: MacAddress? = MacAddress(bytes: [0, 1, 2, 3, 4, 5])
            if let probeMac = MacAddress(bytes: [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]) {
                let _: String = probeMac.hexString
            }
            let _: String = String(hexadecimalBytes: [0x00, 0x0A, 0xFF])
            let _: String = String(hexadecimalValue: 0x1F)
            let _: String = String(
                hexadecimalValue: 0x1F, uppercase: true, minimumDigits: 4, prefixed: true
            )
            let _: MacAddressKind = .base
            let _: (MacAddressKind) throws(EspError) -> MacAddress = ESP.macAddress
            let _: (MacAddress, MacAddressKind) throws(EspError) -> Void = ESP.setMacAddress
            let _: UInt64 = ESP.microsecondsSinceBoot
            ESP.dumpTimers()
            let timer = try ESP.Timer(name: "probe")
            try timer.startOnce(afterMilliseconds: 1) {}
            try timer.stop()
            try timer.startPeriodic(periodMilliseconds: 1000) {}
            let _: Bool = timer.isActive
            try timer.restartPeriodic(periodMilliseconds: 1000) {}
            try timer.restartPeriodic(
                periodMilliseconds: 1000,
                firstFireAfterMilliseconds: 1000
            ) {}
            try timer.restartOnce(afterMilliseconds: 1000) {}
            try timer.stop()
            try timer.delete()
            let _: () throws(EspError) -> Void = { try ESP.lightSleep(milliseconds: 1) }
            let _: Int64 = ESP.retainedAcrossDeepSleep
            ESP.retainedAcrossDeepSleep = 1
            let _: ESP.WakeupCauses = ESP.wakeupCauses
            let timerCause: ESP.WakeupCauses = .timer
            let _: Bool = ESP.wakeupCauses.contains(timerCause)
            let _: Int64 = ESP.wallClockMicroseconds
            ESP.flushConsoleOutput()
            try ESP.enableTimerWakeup(afterMilliseconds: 1)
            try ESP.enableGpioWakeup(pin: 9, wakesWhenHigh: false)
            let _: Bool = ESP.isGpioHigh(9)
            try ESP.enableExternalWakeup(pins: [2, 4])
            let _: Int? = ESP.externalWakeupPin
            let _: () throws(EspError) -> Void = { try ESP.lightSleep() }
            let _: () -> Never = ESP.enterDeepSleep
            try ESP.configurePowerManagement(
                ESP.PowerManagementConfiguration(
                    maximumFrequencyMegahertz: 160,
                    minimumFrequencyMegahertz: 40,
                    lightSleepEnabled: true
                )
            )
            let _: ESP.PowerManagementConfiguration? = ESP.powerManagementConfiguration
            ESP.dumpPowerManagementLocks()
            let pmLockKind: ESP.PowerManagementLockKind = .noLightSleep
            let _: ESP.PowerManagementLockKind = .cpuFrequencyMaximum
            let _: ESP.PowerManagementLockKind = .apbFrequencyMaximum
            let pmLock = try ESP.PowerManagementLock(kind: pmLockKind, name: "probe")
            try pmLock.acquire()
            try pmLock.release()
            let task = try ESP.Task(name: "probe") {}
            let _: Bool = task.waitForCompletion(timeoutMilliseconds: 1000)
            task.join()
            let _: UInt = task.identifier
            let _: UInt32 = ESP.currentTaskPriority
            let _: String = ESP.currentTaskName
            let _: UInt32 = ESP.currentTaskFreeStackBytes
            let _: UInt = ESP.currentTaskIdentifier
            ESP.printAllTaskHeapOverview()
            ESP.printHeapOverview(for: task)
            ESP.printAllTaskHeapStatistics()
            ESP.printHeapStatistics(for: task)
            let _: UInt32 = ESP.random()
            let queue = try ESP.MessageQueue(capacity: 2)
            queue.send(1)
            let _: Int32? = queue.receive(timeoutMilliseconds: 0)
            queue.close()
            let _: () throws(EspError) -> Void = {
                try ESP.TaskWatchdog.configure(
                    timeoutMilliseconds: 1000,
                    idleCoreMask: 1,
                    triggerPanic: false
                )
            }
            let _: () throws(EspError) -> Void = { try ESP.TaskWatchdog.deinitialize() }
            let _: () throws(EspError) -> Void = { try ESP.TaskWatchdog.addCurrentTask() }
            let _: () throws(EspError) -> Void = { try ESP.TaskWatchdog.removeCurrentTask() }
            let _: () throws(EspError) -> Void = { try ESP.TaskWatchdog.resetCurrentTask() }
            let _: Bool = ESP.TaskWatchdog.currentTaskIsSubscribed()
            let user = try ESP.TaskWatchdog.addUser(named: "probe")
            try user.reset()
            try user.remove()
            let base = EventBase("PROBE")
            let loop = try EventLoop(queueSize: 4)
            let token = try loop.addHandler(for: base, eventID: 1) { event in
                let _: String = event.base
                let _: Int32 = event.id
                let _: Int32? = event.intValue
            }
            try loop.post(base: base, eventID: 1)
            try loop.post(base: base, eventID: 1, intValue: 7)
            try loop.run(timeoutMilliseconds: 1)
            loop.removeHandler(token)
            loop.destroy()
            let defaultLoop = try EventLoop.createDefault()
            defaultLoop.destroy()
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
            let _: (AddressableLED) throws -> Void = probeESPPeripherals
            let _: (Int, Int) throws -> AddressableLEDStrip = { try AddressableLEDStrip(gpio: $0, pixelCount: $1) }
            let _: (UInt32, TimerCountDirection) throws(EspError) -> GeneralPurposeTimer = { try GeneralPurposeTimer(resolutionHz: $0, direction: $1) }
            let _: (Int) throws -> SigmaDeltaChannel = { try SigmaDeltaChannel(gpio: $0) }
            let _: (Int, Int) throws(EspError) -> TemperatureSensor = { try TemperatureSensor(minimumCelsius: $0, maximumCelsius: $1) }
            let _: PWMResolution = .bits13
            let _: WirelessAuthenticationMode = .wpa2Personal
            let _: WirelessAuthenticationMode = .unknown
            let _: (WirelessScanner) throws(EspError) -> [WirelessAccessPoint] = probeWirelessScanner
            let _ = WirelessScanner()
            let _: () throws(EspError) -> Void = probeWirelessHotspot
            let _ = WirelessHotspot.self
            let _: () throws(EspError) -> Void = probeNetwork
            let _: BluetoothAdvertisement = BluetoothAdvertisement(name: "Probe")
            let _: GATTCharacteristicProperties = [.write, .writeWithoutResponse, .notify]
            let _: (BluetoothUUID) -> BluetoothUUID? = { BluetoothUUID($0.uuidString) }
            let _: (BluetoothPeripheral) throws(EspError) -> Void = probeBluetoothPeripheral
            let _: (BluetoothAdvertiser) throws(EspError) -> Void = { try $0.start() }
            let _ = probeSystemCore
            let _ = probeStorage
        }

        """
}
