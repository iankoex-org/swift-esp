import Foundation
import Testing

@testable import ESPSDKCore

@Suite("Versions and targets")
struct VersionTests {
    @Test("Swift version parsing normalizes to three components")
    func swiftVersion() {
        #expect(Versions.swiftVersion(from: "Swift version 6.4.4 (swift-6.4.4-RELEASE)") == "6.4.4")
        #expect(Versions.swiftVersion(from: "Swift version 6.4 (swift-6.4-RELEASE)") == "6.4.0")
        #expect(Versions.swiftVersion(from: "no version here") == nil)
    }

    @Test("ESP-IDF version prefers version.txt")
    func idfVersionFile() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "v6.1.1\n".write(toFile: FileOps.join(root, "version.txt"), atomically: true, encoding: .utf8)
        #expect(await Versions.idfVersion(idfPath: root) == "6.1.1")
    }

    @Test("ESP-IDF version falls back to version.cmake")
    func idfVersionCMake() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let cmake = """
            set(IDF_VERSION_MAJOR 6)
            set(IDF_VERSION_MINOR 1)
            set(IDF_VERSION_PATCH 0)
            """
        try FileOps.write(cmake, to: FileOps.join(root, "tools/cmake/version.cmake"))
        #expect(await Versions.idfVersion(idfPath: root) == "6.1.0")
    }

    @Test("ESP-IDF version includes the patch component")
    func idfVersionPatch() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileOps.write("v6.1.1\n", to: FileOps.join(root, "version.txt"))
        #expect(await Versions.idfVersion(idfPath: root) == "6.1.1")
    }

    @Test("Target to GCC toolchain mapping")
    func targetMapping() throws {
        #expect(try Targets.toolchainName(for: "esp32c6") == "riscv32-esp-elf")
        #expect(throws: ToolError.self) { try Targets.toolchainName(for: "esp32s3") }
        #expect(throws: ToolError.self) { try Targets.toolchainName(for: "esp32x") }
    }

    @Test("Natural version ordering")
    func naturalOrder() {
        let values = ["esp-13.2.0_20230928", "esp-15.2.0_20251204", "esp-9.0.0"]
            .sorted(by: naturalCompare)
        #expect(values.last == "esp-15.2.0_20251204")
    }
}

@Suite("Target flags")
struct TargetFlagsTests {
    @Test("Derives triple, march and mabi from compile_commands")
    func fromCompileCommands() throws {
        let json = """
            [{"file": "/tmp/main.c",
              "command": "/tools/riscv32-esp-elf-gcc -march=rv32imac_zicsr_zifencei -mabi=ilp32 -c main.c"}]
            """
        let flags = try TargetFlags.derive(compileCommands: Data(json.utf8), cflags: nil)
        #expect(flags.triple == "riscv32-none-none-eabi")
        #expect(flags.march == "rv32imac_zicsr_zifencei")
        #expect(flags.mabi == "ilp32")
    }

    @Test("Falls back to cflags and strips vendor extensions")
    func cflagsFallback() throws {
        let json = """
            [{"file": "/tmp/main.c", "command": "/tools/riscv32-esp-elf-gcc -c main.c"}]
            """
        let flags = try TargetFlags.derive(
            compileCommands: Data(json.utf8),
            cflags: "-march=rv32imac_xvendor\n"
        )
        #expect(flags.march == "rv32imac")
        #expect(flags.mabi == "ilp32")
    }

    @Test("Rejects output without a RISC-V compiler")
    func rejectsNonRiscv() {
        let json = #"[{"file": "/tmp/main.c", "command": "/tools/clang -march=x86-64 -c main.c"}]"#
        #expect(throws: ToolError.self) {
            try TargetFlags.derive(compileCommands: Data(json.utf8), cflags: nil)
        }
    }
}

@Suite("EIM resolution")
struct EIMTests {
    @Test("Prefers the selected finished installation")
    func selection() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let activation = FileOps.join(root, "activate.sh")
        try FileOps.write("#!/bin/sh\n", to: activation)

        let json = """
            {
              "idfInstalled": [
                {"id": "a", "name": "v6.1.1", "path": "/idf/a", "idfToolsPath": "/tools/a",
                 "activationScript": "\(activation)", "status": "finished"},
                {"id": "b", "name": "v6.1.1", "path": "/idf/b", "idfToolsPath": "/tools/b",
                 "activationScript": "\(activation)", "status": "in_progress"}
              ],
              "idfSelectedId": "a"
            }
            """
        let state = FileOps.join(root, "eim_idf.json")
        try FileOps.write(json, to: state)

        let installation = try EIM.resolve(jsonPathOverride: state)
        #expect(installation.idfPath == "/idf/a")

        let byName = try EIM.resolve(name: "v6.1.1", jsonPathOverride: state)
        #expect(byName.idfPath == "/idf/a")
    }

    @Test("Missing state file produces a helpful error")
    func missingState() {
        #expect(throws: ToolError.self) {
            try EIM.resolve(jsonPathOverride: "/definitely/missing/eim_idf.json")
        }
    }
}

@Suite("Include directory rules")
struct IncludeTests {
    @Test("Collects -I flags, vendored components, and skips host-only components")
    func includeRules() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }

        let idfPath = FileOps.join(root, "idf")
        let extra = FileOps.join(root, "extra/include")
        let other = FileOps.join(root, "other/include")
        let wifiInclude = FileOps.join(idfPath, "components/esp_wifi/include")
        let wifiTarget = FileOps.join(idfPath, "components/esp_wifi/esp32c6/include")
        let linuxInclude = FileOps.join(idfPath, "components/linux/include")
        let btAPI = FileOps.join(idfPath, "components/bt/common/api/include/api")

        for directory in [extra, other, wifiInclude, wifiTarget, linuxInclude, btAPI] {
            try FileOps.ensureDirectory(directory)
        }

        let command = "/tools/riscv32-esp-elf-gcc -I\(extra) -I \(other) -c main.c"
        let compile = """
            [{"file": "/tmp/main.c", "command": "\(command)"}]
            """

        let directories = try IncludeCollector.includeDirectories(
            compileCommands: Data(compile.utf8),
            idfPath: idfPath,
            target: "esp32c6"
        )

        #expect(directories.first == extra)
        #expect(directories.contains(other))
        #expect(directories.contains(wifiInclude))
        #expect(directories.contains(wifiTarget))
        #expect(directories.contains(btAPI))
        #expect(!directories.contains(linuxInclude))
        #expect(Set(directories).count == directories.count)
    }
}

@Suite("File operations")
struct FileOpsTests {
    @Test("Executable lookup returns an absolute path")
    func executableLookup() {
        #expect(ExecutableLookup.path(named: "sh")?.hasPrefix("/") == true)
    }

    @Test("copyTree dereferences symlinks and merges directories")
    func copyTree() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }

        let source = FileOps.join(root, "source")
        let destination = FileOps.join(root, "destination")
        try FileOps.ensureDirectory(FileOps.join(source, "sub"))
        try FileOps.write("hello", to: FileOps.join(source, "sub/file.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: FileOps.join(source, "link.txt"),
            withDestinationPath: FileOps.join(source, "sub/file.txt")
        )

        try FileOps.copyTree(from: source, to: destination)

        #expect(try String(contentsOfFile: FileOps.join(destination, "link.txt"), encoding: .utf8) == "hello")
        #expect(try FileOps.symlinks(in: destination).isEmpty)
    }
}

@Suite("Templates")
struct TemplateTests {
    @Test("Bundle metadata is valid JSON")
    func metadataJSON() throws {
        let flags = TargetFlags(triple: "riscv32-none-none-eabi", march: "rv32imac", mabi: "ilp32")
        let documents = [
            Templates.swiftSDKJSON(triple: flags.triple),
            Templates.toolsetJSON(flags: flags),
            Templates.artifactInfoJSON(
                name: "swift-6.4.4_esp32c6-idf6.1.1-0.1.5",
                supportedTriples: Templates.supportedHostTriples,
                version: "0.1.0"
            ),
            Templates.bundleInfoJSON(
                swiftVersion: "6.4.4",
                idfVersion: "6.1.1",
                target: "esp32c6",
                triple: "riscv32-none-none-eabi",
                revision: "0.1.5"
            ),
        ]
        for document in documents {
            let data = try #require(document.data(using: .utf8))
            #expect((try? JSONSerialization.jsonObject(with: data)) != nil)
        }
    }

    @Test("Probe package points at the checkout")
    func probePackage() {
        let package = Templates.probePackage(repoPath: "/tmp/swift-esp")
        #expect(package.contains(".package(name: \"swift-esp\", path: \"/tmp/swift-esp\")"))
        #expect(package.contains("ESPStorage"))
        #expect(!package.contains("ESPBindings"))
        #expect(!package.contains("ESPShims"))
        #expect(package.contains("ESPPeripherals"))
        #expect(package.contains(".product(name: \"ESPWiFi\", package: \"swift-esp\")"))
        #expect(Templates.probeSource.contains("import ESPPeripherals"))
        #expect(Templates.probeSource.contains("AddressableLED"))
        #expect(Templates.probeSource.contains("AddressableLEDStrip"))
        #expect(Templates.probeSource.contains("PWMLED"))
        #expect(Templates.probeSource.contains("PWMChannel"))
        #expect(Templates.probeSource.contains("GeneralPurposeTimer"))
        #expect(Templates.probeSource.contains("TimerAlarm"))
        #expect(Templates.probeSource.contains("SigmaDeltaChannel"))
        #expect(Templates.probeSource.contains("TemperatureSensor"))
        #expect(Templates.probeSource.contains("TemperatureThresholdEvent"))
        #expect(Templates.probeSource.contains("I2SChannel"))
        #expect(Templates.probeSource.contains("I2SDataBitWidth"))
        #expect(Templates.probeSource.contains("standardDuplex"))
        #expect(Templates.probeSource.contains("tdmDuplex"))
        #expect(Templates.probeSource.contains("pdmTransmitter"))
        #expect(Templates.probeSource.contains("UART"))
        #expect(Templates.probeSource.contains("UARTConfiguration"))
        #expect(Templates.probeSource.contains("UARTVFSSession"))
        #expect(Templates.probeSource.contains("openVFSSession"))
        #expect(Templates.probeSource.contains("waitForReadable"))
        #expect(Templates.probeSource.contains("import ESPWiFi"))
        #expect(Templates.probeSource.contains("WirelessScanner"))
        #expect(Templates.probeSource.contains("WirelessHotspot"))
        #expect(Templates.probeSource.contains("WirelessHotspotSecurity"))
        #expect(Templates.probeSource.contains("WirelessHotspotEvent"))
        #expect(Templates.probeSource.contains("WirelessClient"))
        #expect(Templates.probeSource.contains("import ESPStorage"))
        #expect(Templates.probeSource.contains("probeStorage"))
        #expect(Templates.probeSource.contains("NvsStatistics"))
        #expect(Templates.probeSource.contains("NvsEntryInfo"))
        #expect(Templates.probeSource.contains("NvsValueType"))
        #expect(Templates.probeSource.contains("findAll"))
        #expect(Templates.probeSource.contains("findFirst"))
        #expect(Templates.probeSource.contains("ESP.restart"))
        #expect(Templates.probeSource.contains("restartChip"))
        #expect(Templates.probeSource.contains("PartitionType = .unknown"))
        #expect(Templates.probeSource.contains("PartitionSubtype = .unknown"))
        #expect(Templates.probeSource.contains("FileSystem.mount"))
        #expect(Templates.probeSource.contains("FileSystemKind"))
        #expect(Templates.probeSource.contains("FileSystemInfo"))
        #expect(Templates.probeSource.contains("FileMetadata"))
        #expect(Templates.probeSource.contains("DirectoryEntry"))
        #expect(Templates.probeSource.contains("WearLevelledBlockDevice"))
        #expect(Templates.probeSource.contains("BlockDeviceGeometry"))
        #expect(Templates.probeSource.contains("stack.mountFat"))
        #expect(Templates.probeSource.contains(".littlefs, at: \"/littlefs\""))
        #expect(Templates.probeSource.contains(".fat, at: \"/spiflash\""))
        #expect(Templates.probeSource.contains("readOnly: true"))
        #expect(Templates.probeSource.contains(".fat, at: \"/fat\""))
        #expect(Templates.probeSource.contains("try stack.release()"))
        #expect(!Templates.probeSource.contains("ESPBindings"))
        #expect(!Templates.probeSource.contains("ESPShims"))
        #expect(Templates.probeSource.contains("probeSystemCore"))
        #expect(Templates.probeSource.contains("ESP.Timer"))
        #expect(Templates.probeSource.contains("ESP.Task"))
        #expect(Templates.probeSource.contains("ESP.MessageQueue"))
        #expect(Templates.probeSource.contains("ESP.TaskWatchdog"))
        #expect(Templates.probeSource.contains("EventLoop"))
        #expect(Templates.probeSource.contains("MacAddress"))
        #expect(Templates.probeSource.contains("hexString"))
        #expect(Templates.probeSource.contains("String(hexadecimalBytes:"))
        #expect(Templates.probeSource.contains("hexadecimalValue: 0x1F"))
        #expect(Templates.probeSource.contains("minimumDigits: 4, prefixed: true"))
        #expect(Templates.probeSource.contains("restartPeriodic"))
        #expect(Templates.probeSource.contains("restartOnce"))
        #expect(Templates.probeSource.contains("isActive"))
        #expect(Templates.probeSource.contains("waitForCompletion"))
        #expect(Templates.probeSource.contains("setDefaultLevel"))
        #expect(Templates.probeSource.contains("import ESPBluetooth"))
        #expect(Templates.probeSource.contains("BluetoothPeripheral"))
        #expect(Templates.probeSource.contains("BluetoothAdvertiser"))
        #expect(Templates.probeSource.contains("BluetoothUUID"))
        #expect(Templates.probeSource.contains("GATTService"))
        #expect(package.contains(".product(name: \"ESPNetwork\", package: \"swift-esp\")"))
        #expect(Templates.probeSource.contains("import ESPNetwork"))
        #expect(Templates.probeSource.contains("DNSRedirectServer"))
        #expect(Templates.probeSource.contains("HTTPServer"))
        #expect(Templates.probeSource.contains("IPv4Address"))
        #expect(Templates.probeSource.contains("BluetoothAdvertisingMode"))
        #expect(Templates.probeSource.contains("rawAdvertisingData"))
        #expect(Templates.probeSource.contains("rawScanResponseData"))
        #expect(Templates.probeSource.contains("BluetoothExtendedAdvertiser"))
        #expect(Templates.probeSource.contains("BluetoothExtendedAdvertisingSet"))
        #expect(Templates.probeSource.contains("BluetoothExtendedAdvertisingParameters"))
        #expect(Templates.probeSource.contains("BluetoothExtendedAdvertisingProperties"))
        #expect(Templates.probeSource.contains("BluetoothPeriodicAdvertisingParameters"))
        #expect(Templates.probeSource.contains("BluetoothAdvertisingPHY"))
        #expect(Templates.probeSource.contains("usesStaticRandomAddress"))
        #expect(Templates.probeSource.contains("includesTransmitPower: true"))
        #expect(Templates.probeSource.contains("properties: .connectable"))
        #expect(Templates.probeSource.contains("properties: .scannable"))
        #expect(Templates.probeSource.contains("properties: .legacyConnectable"))
        #expect(Templates.probeSource.contains("properties: .legacyScannable"))
        #expect(Templates.probeSource.contains("properties: .legacyNonConnectable"))
        #expect(Templates.probeSource.contains("properties: .nonConnectableNonScannable"))
        #expect(Templates.probeSource.contains("primaryPHY: .coded"))
        #expect(Templates.probeSource.contains("secondaryPHY: .twoM"))
        #expect(Templates.probeSource.contains("secondaryPHY: .coded"))
        #expect(Templates.probeSource.contains("usesStaticRandomAddress: false"))
        #expect(Templates.probeSource.contains("sid: 15"))
        #expect(Templates.probeSource.contains("intervalMilliseconds: 8"))
        #expect(Templates.probeSource.contains("intervalMilliseconds: 20"))
    }

    @Test("Toolchain finder requires the bundle's Swift version")
    func findToolchainVersionCheck() {
        let script = Templates.findToolchain(expectedSwiftVersion: "6.4.4")
        #expect(script.contains("SWIFT_ESP_REQUIRED_SWIFT='6.4.4'"))
        #expect(script.contains("Swift version"))
    }
}

@Suite("Bundle portability")
struct PortabilityTests {
    @Test("Rejects symlinks in the bundle")
    func rejectsSymlinks() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let bundle = FileOps.join(root, "bundle")
        try FileOps.ensureDirectory(bundle)
        try FileOps.write("x", to: FileOps.join(bundle, "file"))
        try FileManager.default.createSymbolicLink(
            atPath: FileOps.join(bundle, "link"),
            withDestinationPath: FileOps.join(bundle, "file")
        )

        #expect(throws: ToolError.self) {
            try BundleBuilder.checkPortability(bundle: bundle, idfPath: "/idf", sysroot: "/sysroot")
        }
    }

    @Test("Rejects build-machine paths")
    func rejectsLeaks() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let bundle = FileOps.join(root, "bundle")
        try FileOps.ensureDirectory(bundle)
        try FileOps.write("home is \(FileOps.homeDirectory())\n", to: FileOps.join(bundle, "file"))

        #expect(throws: ToolError.self) {
            try BundleBuilder.checkPortability(bundle: bundle, idfPath: "/idf", sysroot: "/sysroot")
        }
    }

    @Test("Accepts a clean bundle")
    func acceptsCleanBundle() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let bundle = FileOps.join(root, "bundle")
        try FileOps.ensureDirectory(bundle)
        try FileOps.write("clean\n", to: FileOps.join(bundle, "file"))

        try BundleBuilder.checkPortability(bundle: bundle, idfPath: "/idf", sysroot: "/sysroot")
    }
}

private func temporaryDirectory() throws -> String {
    let path = FileOps.join(
        NSTemporaryDirectory(),
        "swift-esp-tests-\(UUID().uuidString)"
    )
    try FileOps.ensureDirectory(path)
    return path
}

@Suite("Bluetooth extended advertising validation")
struct BluetoothExtendedAdvertisingValidationTests {
    private enum PHY: Equatable {
        case oneM, twoM, coded
    }

    private enum Properties: Equatable {
        case nonConnectableNonScannable, connectable, scannable, legacyConnectable
        case legacyScannable, legacyNonConnectable
    }

    private struct Parameters: Equatable {
        let properties: Properties
        let intervalMilliseconds: UInt32
        let primaryPHY: PHY
        let secondaryPHY: PHY
        let sid: UInt8
    }

    private struct PeriodicParameters: Equatable {
        let intervalMilliseconds: UInt32
        let includesTransmitPower: Bool
    }

    private struct SetConfig: Equatable {
        let parameters: Parameters
        let advertisingData: [UInt8]
        let scanResponseData: [UInt8]?
        let periodicParameters: PeriodicParameters?
        let periodicData: [UInt8]?
        let usesStaticRandomAddress: Bool

        init(
            parameters: Parameters,
            advertisingData: [UInt8],
            scanResponseData: [UInt8]? = nil,
            periodicParameters: PeriodicParameters? = nil,
            periodicData: [UInt8]? = nil,
            usesStaticRandomAddress: Bool = true
        ) {
            self.parameters = parameters
            self.advertisingData = advertisingData
            self.scanResponseData = scanResponseData
            self.periodicParameters = periodicParameters
            self.periodicData = periodicData
            self.usesStaticRandomAddress = usesStaticRandomAddress
        }
    }

    /// Mirrors `BluetoothExtendedAdvertisingSession.advertisingInterval(milliseconds:)`
    /// in `Sources/ESPBluetooth/Internal/BluetoothExtendedAdvertisingSession.swift`.
    private static func extendedIntervalUnits(_ milliseconds: UInt32) -> UInt32? {
        let units = (UInt64(milliseconds) * 1000) / 625
        guard milliseconds >= 20, units <= 0xFFFFFF else { return nil }
        return UInt32(units)
    }

    /// Mirrors the periodic interval guard in
    /// `BluetoothExtendedAdvertisingSession.setPeriodicParameters(_:index:)`.
    private static func periodicIntervalUnits(_ milliseconds: UInt32) -> UInt32? {
        let units = (UInt64(milliseconds) * 1000) / 1250
        guard milliseconds >= 8,
              milliseconds <= 81918,
              units >= 6,
              units <= 0xFFFF else { return nil }
        return UInt32(units)
    }

    /// Mirrors `BluetoothExtendedAdvertisingSession.validatePayload(_:label:)`.
    private static func payloadIsValid(_ data: [UInt8]) -> Bool {
        !data.isEmpty && data.count <= 255
    }

    /// Mirrors `BluetoothExtendedAdvertiser.validate(_:)` plus
    /// `BluetoothExtendedAdvertisingSession.setParameters(_:index:usesStaticRandomAddress:)`
    /// and `setPeriodicParameters(_:index:)` range checks.
    private static func setsAreValid(_ sets: [SetConfig]) -> Bool {
        guard !sets.isEmpty, sets.count <= 10 else { return false }
        for set in sets {
            let properties = set.parameters.properties
            let isLegacy = properties == .legacyConnectable
                || properties == .legacyScannable
                || properties == .legacyNonConnectable
            let isScannableOnly = properties == .scannable
            let acceptsScanResponse = properties == .scannable
                || properties == .legacyConnectable
                || properties == .legacyScannable
            let maxPayloadLength = isLegacy ? 31 : 255
            guard set.advertisingData.count <= maxPayloadLength else { return false }
            if isScannableOnly && !set.advertisingData.isEmpty { return false }
            guard extendedIntervalUnits(set.parameters.intervalMilliseconds) != nil else { return false }
            guard set.parameters.sid <= 15 else { return false }
            guard set.parameters.primaryPHY != .twoM else { return false }
            if let scanResponseData = set.scanResponseData {
                guard acceptsScanResponse else { return false }
                guard payloadIsValid(scanResponseData), scanResponseData.count <= maxPayloadLength else { return false }
            }
            if let periodicData = set.periodicData {
                guard payloadIsValid(periodicData), set.periodicParameters != nil else { return false }
            }
            if let periodicParameters = set.periodicParameters {
                guard periodicIntervalUnits(periodicParameters.intervalMilliseconds) != nil else { return false }
            }
        }
        return true
    }

    /// Host-side model of registration/start/stop ordering used to check the
    /// cancellation-safe and rollback rules in
    /// `BluetoothExtendedAdvertisingSession` (`register()`, `start(instances:)`,
    /// `startPeriodic(index:)`, `perform(_:request:)`, `stop()` in
    /// `Sources/ESPBluetooth/Internal/BluetoothExtendedAdvertisingSession.swift`).
    private final class SessionModel {
        var stopped = false
        var registered = false
        var registerInProgress = false
        var registerCalls = 0
        var unregisterCalls = 0
        var started: [UInt8] = []
        var requestedStarts: [UInt8] = []
        var periodicStarted: [UInt8] = []
        var requestedPeriodic: [UInt8] = []
        var stopRequests: [UInt8] = []
        var periodicStopRequests: [UInt8] = []

        func beginRegister() -> Bool {
            if stopped { return false }
            registerCalls += 1
            registerInProgress = true
            return true
        }

        func finishRegister() -> Bool {
            registerInProgress = false
            if stopped {
                unregisterCalls += 1
                registered = false
                return false
            }
            registered = true
            return true
        }

        func register() -> Bool {
            guard beginRegister() else { return false }
            return finishRegister()
        }

        func beginStart(_ instances: [UInt8]) -> Bool {
            if stopped { return false }
            for instance in instances where !requestedStarts.contains(instance) {
                requestedStarts.append(instance)
            }
            return true
        }

        func completeStart(_ instances: [UInt8]) {
            for instance in instances {
                requestedStarts.removeAll { $0 == instance }
                if !stopped && !started.contains(instance) {
                    started.append(instance)
                }
            }
        }

        func failStart(_ instances: [UInt8]) {
            requestedStarts.removeAll { instances.contains($0) }
        }

        /// Mirrors `start(instances:)` catch for `EspError.timeout`: the
        /// requested intents stay until `stop()` stops the in-flight start.
        func timeoutStart(_ instances: [UInt8]) {
            _ = instances
        }

        func beginPeriodic(_ index: UInt8) -> Bool {
            if stopped { return false }
            if !requestedPeriodic.contains(index) {
                requestedPeriodic.append(index)
            }
            return true
        }

        func completePeriodic(_ index: UInt8) {
            requestedPeriodic.removeAll { $0 == index }
            if !stopped && !periodicStarted.contains(index) {
                periodicStarted.append(index)
            }
        }

        /// Mirrors `startPeriodic(index:)` catch for `EspError.timeout`: the
        /// requested periodic intent stays until `stop()` stops it.
        func timeoutPeriodic(_ index: UInt8) {
            _ = index
        }

        func stop() {
            if stopped { return }
            stopped = true
            if registered {
                registered = false
                unregisterCalls += 1
            }
            var allStarted = started
            for instance in requestedStarts where !allStarted.contains(instance) {
                allStarted.append(instance)
            }
            var allPeriodic = periodicStarted
            for index in requestedPeriodic where !allPeriodic.contains(index) {
                allPeriodic.append(index)
            }
            started.removeAll()
            requestedStarts.removeAll()
            periodicStarted.removeAll()
            requestedPeriodic.removeAll()
            stopRequests.append(contentsOf: allStarted)
            periodicStopRequests.append(contentsOf: allPeriodic)
        }
    }

    @Test("Extended advertising interval boundaries and conversion")
    func extendedIntervals() {
        #expect(Self.extendedIntervalUnits(0) == nil)
        #expect(Self.extendedIntervalUnits(19) == nil)
        #expect(Self.extendedIntervalUnits(20) == 32)
        #expect(Self.extendedIntervalUnits(30) == 48)
        #expect(Self.extendedIntervalUnits(375) == 600)
        #expect(Self.extendedIntervalUnits(10_485_759) == 16_777_214)
        #expect(Self.extendedIntervalUnits(10_485_760) == nil)
    }

    @Test("Periodic advertising interval boundaries and conversion")
    func periodicIntervals() {
        #expect(Self.periodicIntervalUnits(0) == nil)
        #expect(Self.periodicIntervalUnits(7) == nil)
        #expect(Self.periodicIntervalUnits(8) == 6)
        #expect(Self.periodicIntervalUnits(80) == 64)
        #expect(Self.periodicIntervalUnits(750) == 600)
        #expect(Self.periodicIntervalUnits(81_918) == 65_534)
        #expect(Self.periodicIntervalUnits(81_919) == nil)
    }

    @Test("Payload length limits")
    func payloadLimits() {
        #expect(!Self.payloadIsValid([]))
        #expect(Self.payloadIsValid([0x02]))
        #expect(Self.payloadIsValid(Array(repeating: 0, count: 255)))
        #expect(!Self.payloadIsValid(Array(repeating: 0, count: 256)))
    }

    @Test("SID, primary PHY and set validation rules")
    func setValidation() {
        let base = Parameters(
            properties: .nonConnectableNonScannable,
            intervalMilliseconds: 30,
            primaryPHY: .oneM,
            secondaryPHY: .twoM,
            sid: 0
        )
        #expect(Self.setsAreValid([SetConfig(parameters: base, advertisingData: [0x02])]))
        #expect(Self.setsAreValid([SetConfig(parameters: base, advertisingData: [])]))
        #expect(!Self.setsAreValid([]))
        #expect(!Self.setsAreValid([SetConfig(parameters: base, advertisingData: [0x02], scanResponseData: [0x03])]))
        #expect(Self.setsAreValid([
            SetConfig(
                parameters: Parameters(
                    properties: .connectable,
                    intervalMilliseconds: 20,
                    primaryPHY: .coded,
                    secondaryPHY: .twoM,
                    sid: 15
                ),
                advertisingData: [0x02],
                periodicParameters: PeriodicParameters(intervalMilliseconds: 8, includesTransmitPower: true),
                periodicData: [0x04],
                usesStaticRandomAddress: false
            )
        ]))
        // Scan response data is only valid on scannable sets.
        #expect(!Self.setsAreValid([SetConfig(
            parameters: Parameters(
                properties: .connectable, intervalMilliseconds: 20,
                primaryPHY: .oneM, secondaryPHY: .oneM, sid: 0
            ),
            advertisingData: [0x02],
            scanResponseData: [0x03]
        )]))
        // Scannable extended sets must have empty advertising data; their
        // payload goes in scan response data.
        let scannable = Parameters(
            properties: .scannable, intervalMilliseconds: 40,
            primaryPHY: .oneM, secondaryPHY: .twoM, sid: 1
        )
        #expect(Self.setsAreValid([SetConfig(
            parameters: scannable,
            advertisingData: [],
            scanResponseData: [0x02, 0x01, 0x06]
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: scannable,
            advertisingData: [0x02, 0x01, 0x06],
            scanResponseData: [0x02, 0x01, 0x06]
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: scannable,
            advertisingData: [],
            scanResponseData: []
        )]))
        // Extended payloads allow up to 255 bytes; legacy sets are limited to 31.
        #expect(Self.setsAreValid([SetConfig(
            parameters: base,
            advertisingData: Array(repeating: 0x00, count: 255)
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: base,
            advertisingData: Array(repeating: 0x00, count: 256)
        )]))
        let legacy = Parameters(
            properties: .legacyConnectable, intervalMilliseconds: 43,
            primaryPHY: .oneM, secondaryPHY: .oneM, sid: 2
        )
        #expect(Self.setsAreValid([SetConfig(
            parameters: legacy,
            advertisingData: Array(repeating: 0x00, count: 31),
            scanResponseData: Array(repeating: 0x00, count: 31)
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: legacy,
            advertisingData: Array(repeating: 0x00, count: 32)
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: legacy,
            advertisingData: [],
            scanResponseData: Array(repeating: 0x00, count: 32)
        )]))
        let legacyScannable = Parameters(
            properties: .legacyScannable, intervalMilliseconds: 30,
            primaryPHY: .oneM, secondaryPHY: .oneM, sid: 4
        )
        #expect(Self.setsAreValid([SetConfig(
            parameters: legacyScannable,
            advertisingData: [],
            scanResponseData: Array(repeating: 0x00, count: 31)
        )]))
        // Legacy ADV_SCAN_IND carries advertising data directly in the PDU;
        // scan response data is optional.
        #expect(Self.setsAreValid([SetConfig(
            parameters: legacyScannable,
            advertisingData: [0x02, 0x01, 0x06]
        )]))
        #expect(Self.setsAreValid([SetConfig(
            parameters: legacyScannable,
            advertisingData: Array(repeating: 0x00, count: 31),
            scanResponseData: Array(repeating: 0x00, count: 31)
        )]))
        #expect(Self.setsAreValid([SetConfig(
            parameters: legacyScannable,
            advertisingData: [0x02],
            scanResponseData: [0x03]
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: legacyScannable,
            advertisingData: Array(repeating: 0x00, count: 32)
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: legacyScannable,
            advertisingData: [],
            scanResponseData: Array(repeating: 0x00, count: 32)
        )]))
        let legacyNonConnectable = Parameters(
            properties: .legacyNonConnectable, intervalMilliseconds: 30,
            primaryPHY: .oneM, secondaryPHY: .oneM, sid: 5
        )
        #expect(Self.setsAreValid([SetConfig(
            parameters: legacyNonConnectable,
            advertisingData: Array(repeating: 0x00, count: 31)
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: legacyNonConnectable,
            advertisingData: Array(repeating: 0x00, count: 32)
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: legacyNonConnectable,
            advertisingData: [0x02],
            scanResponseData: [0x03]
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: Parameters(
                properties: .connectable, intervalMilliseconds: 20,
                primaryPHY: .oneM, secondaryPHY: .oneM, sid: 16
            ),
            advertisingData: [0x02]
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: Parameters(
                properties: .connectable, intervalMilliseconds: 20,
                primaryPHY: .twoM, secondaryPHY: .oneM, sid: 0
            ),
            advertisingData: [0x02]
        )]))
        #expect(!Self.setsAreValid([SetConfig(
            parameters: Parameters(
                properties: .connectable, intervalMilliseconds: 20,
                primaryPHY: .oneM, secondaryPHY: .oneM, sid: 0
            ),
            advertisingData: [0x02],
            periodicData: [0x03]
        )]))
    }

    @Test("Multi-adv upstream payload lengths are HCI-valid")
    func multiAdvPayloads() {
        func payload(_ name: String) -> [UInt8] {
            [0x02, 0x01, 0x06, 0x02, 0x0A, 0xEB, UInt8(name.utf8.count + 1), 0x09]
                + Array(name.utf8)
        }
        let adv1M = payload("ESP_MULTI_ADV_1M")
        let rsp2M = payload("ESP_MULTI_ADV_2M")
        let advCoded = payload("ESP_MULTI_ADV_CODED")
        let rspLegacy = payload("ESP_MULTI_ADV_LEGACY")
        #expect(adv1M.count == 24)
        #expect(rsp2M.count == 24)
        #expect(advCoded.count == 27)
        #expect(rspLegacy.count == 28)
        #expect(adv1M[6] == 0x11 && advCoded[6] == 0x14 && rspLegacy[6] == 0x15)
        let sets = [
            SetConfig(
                parameters: Parameters(
                    properties: .connectable, intervalMilliseconds: 30,
                    primaryPHY: .oneM, secondaryPHY: .oneM, sid: 0
                ),
                advertisingData: adv1M
            ),
            SetConfig(
                parameters: Parameters(
                    properties: .scannable, intervalMilliseconds: 40,
                    primaryPHY: .oneM, secondaryPHY: .twoM, sid: 1
                ),
                advertisingData: [],
                scanResponseData: rsp2M
            ),
            SetConfig(
                parameters: Parameters(
                    properties: .legacyConnectable, intervalMilliseconds: 43,
                    primaryPHY: .oneM, secondaryPHY: .oneM, sid: 2
                ),
                advertisingData: advCoded,
                scanResponseData: rspLegacy
            ),
            SetConfig(
                parameters: Parameters(
                    properties: .scannable, intervalMilliseconds: 50,
                    primaryPHY: .oneM, secondaryPHY: .coded, sid: 3
                ),
                advertisingData: [],
                scanResponseData: advCoded
            ),
        ]
        #expect(Self.setsAreValid(sets))
        // The pre-fix configuration (advertising data on scannable sets) is
        // rejected by HCI with 0x12 Invalid HCI Command Parameters.
        var invalid = sets
        invalid[1] = SetConfig(
            parameters: sets[1].parameters,
            advertisingData: rsp2M,
            scanResponseData: rsp2M
        )
        #expect(!Self.setsAreValid(invalid))
    }

    @Test("Failed-start rollback and stop idempotency")
    func rollbackAndIdempotency() {
        let model = SessionModel()
        #expect(model.register())
        #expect(model.beginStart([0, 1]))
        model.failStart([0])
        #expect(model.requestedStarts == [1])
        model.stop()
        #expect(model.stopRequests == [1])
        #expect(model.unregisterCalls == 1)
        model.stop()
        #expect(model.stopRequests == [1])
        #expect(model.unregisterCalls == 1)
    }

    @Test("Start and periodic timeout rollback stops in-flight intents")
    func timeoutRollback() {
        let startModel = SessionModel()
        #expect(startModel.register())
        #expect(startModel.beginStart([0, 1]))
        startModel.timeoutStart([0, 1])
        #expect(startModel.requestedStarts == [0, 1])
        startModel.stop()
        #expect(startModel.stopRequests == [0, 1])
        #expect(startModel.unregisterCalls == 1)

        let periodicModel = SessionModel()
        #expect(periodicModel.register())
        #expect(periodicModel.beginStart([0]))
        periodicModel.completeStart([0])
        #expect(periodicModel.beginPeriodic(0))
        periodicModel.timeoutPeriodic(0)
        #expect(periodicModel.requestedPeriodic == [0])
        periodicModel.stop()
        #expect(periodicModel.stopRequests == [0])
        #expect(periodicModel.periodicStopRequests == [0])
    }

    @Test("Stop before registration and stop during registration unregister safely")
    func cancellationSafeRegistration() {
        let stoppedBefore = SessionModel()
        stoppedBefore.stop()
        #expect(!stoppedBefore.beginRegister())
        #expect(stoppedBefore.unregisterCalls == 0)

        let inProgress = SessionModel()
        #expect(inProgress.beginRegister())
        inProgress.stop()
        #expect(inProgress.unregisterCalls == 0)
        #expect(!inProgress.finishRegister())
        #expect(!inProgress.registered)
        #expect(inProgress.unregisterCalls == 1)
    }

    @Test("Stop during in-flight start or periodic start stops requested instances")
    func inFlightStartCancellation() {
        let model = SessionModel()
        #expect(model.register())
        #expect(model.beginStart([0, 1]))
        #expect(model.beginPeriodic(1))
        model.stop()
        #expect(model.stopRequests == [0, 1])
        #expect(model.periodicStopRequests == [1])
        // Late Bluedroid completions after stop must not mark anything active.
        model.completeStart([0, 1])
        model.completePeriodic(1)
        #expect(model.started.isEmpty)
        #expect(model.periodicStarted.isEmpty)
        #expect(model.stopRequests == [0, 1])
        #expect(model.periodicStopRequests == [1])
    }
}

@Suite("Storage path and argument validation")
struct StorageValidationTests {
    private enum ValidationError: Error, Equatable {
        case invalidArg
        case invalidState
    }

    /// Mirrors `FileSystem.validateMountPath(_:)` in
    /// `Sources/ESPStorage/FileSystem.swift`.
    private static func validateMountPath(_ path: String) throws(ValidationError) {
        let bytes = Array(path.utf8)
        guard bytes.first == 0x2F else { throw .invalidArg }
        for byte in bytes where byte == 0 {
            throw .invalidArg
        }
    }

    /// Mirrors `FileSystem.validateCString(_:)`.
    private static func validateCString(_ value: String) throws(ValidationError) {
        for byte in value.utf8 where byte == 0 {
            throw .invalidArg
        }
    }

    /// Mirrors `FileSystem.resolvedPath(_:)` plus its mount prefix.
    private static func resolvedPath(mountPath: String, _ relativePath: String) throws(ValidationError)
        -> String
    {
        if relativePath.isEmpty {
            return mountPath
        }
        let bytes = Array(relativePath.utf8)
        if bytes.first == 0x2F {
            throw .invalidArg
        }
        for byte in bytes where byte == 0 {
            throw .invalidArg
        }
        return mountPath + "/" + relativePath
    }

    /// Mirrors the `partition` normalization and `maxOpenFiles` guard in
    /// `FileSystem.mount(_:at:partition:formatIfMountFailed:readOnly:maxOpenFiles:)`.
    private static func normalizedLabel(_ partition: String?) throws(ValidationError) -> String? {
        guard let partition, !partition.isEmpty else { return nil }
        try validateCString(partition)
        return partition
    }

    private static func validateMaxOpenFiles(_ maxOpenFiles: Int) throws(ValidationError) -> UInt32 {
        guard maxOpenFiles >= 1, let value = UInt32(exactly: maxOpenFiles) else {
            throw .invalidArg
        }
        return value
    }

    /// Mirrors `WearLevelledBlockDevice.init(partition:)` label validation.
    private static func validateBlockDevicePartition(_ partition: String) throws(ValidationError) {
        guard !partition.isEmpty else { throw .invalidArg }
        try validateCString(partition)
    }

    /// Mirrors the live-mount tracking in `WearLevelledBlockDevice`:
    /// `mountFat` increments, a successful unmount decrements, and `release`
    /// refuses while any mount is live.
    private final class StackModel {
        var handle: Int? = 1
        var liveMounts = 0

        func mountFat() throws(ValidationError) {
            guard handle != nil else { throw .invalidState }
            liveMounts += 1
        }

        func unmount(alreadyUnmounted: Bool = false) throws(ValidationError) {
            guard handle != nil else { throw .invalidState }
            guard !alreadyUnmounted else {
                if liveMounts > 0 { liveMounts -= 1 }
                return
            }
            if liveMounts > 0 { liveMounts -= 1 }
        }

        func release() throws(ValidationError) {
            guard handle != nil else { return }
            guard liveMounts == 0 else { throw .invalidState }
            handle = nil
        }
    }

    @Test("Mount path validation accepts rooted paths and rejects relative or NUL paths")
    func mountPaths() {
        #expect(throws: Never.self) { try Self.validateMountPath("/spiffs") }
        #expect(throws: Never.self) { try Self.validateMountPath("/spiflash/sub") }
        #expect(throws: ValidationError.invalidArg) { try Self.validateMountPath("") }
        #expect(throws: ValidationError.invalidArg) { try Self.validateMountPath("spiffs") }
        #expect(throws: ValidationError.invalidArg) { try Self.validateMountPath("/spi\0ffs") }
    }

    @Test("Partition labels reject NUL and treat nil/empty as default")
    func partitionLabels() throws {
        #expect(try Self.normalizedLabel(nil) == nil)
        #expect(try Self.normalizedLabel("") == nil)
        #expect(try Self.normalizedLabel("storage") == "storage")
        #expect(throws: ValidationError.invalidArg) { try Self.normalizedLabel("sto\0rage") }
        #expect(throws: ValidationError.invalidArg) {
            try Self.validateBlockDevicePartition("")
        }
        #expect(throws: ValidationError.invalidArg) {
            try Self.validateBlockDevicePartition("sto\0rage")
        }
        #expect(throws: Never.self) { try Self.validateBlockDevicePartition("storage") }
    }

    @Test("Relative paths reject leading slashes and NUL, empty resolves to mount root")
    func relativePaths() throws {
        #expect(try Self.resolvedPath(mountPath: "/spiffs", "") == "/spiffs")
        #expect(try Self.resolvedPath(mountPath: "/spiffs", "hello.txt") == "/spiffs/hello.txt")
        #expect(try Self.resolvedPath(mountPath: "/spiflash", "sub/a.txt") == "/spiflash/sub/a.txt")
        #expect(throws: ValidationError.invalidArg) {
            try Self.resolvedPath(mountPath: "/spiffs", "/hello.txt")
        }
        #expect(throws: ValidationError.invalidArg) {
            try Self.resolvedPath(mountPath: "/spiffs", "he\0llo.txt")
        }
    }

    @Test("maxOpenFiles requires at least one and a UInt32 value")
    func maxOpenFiles() throws {
        #expect(try Self.validateMaxOpenFiles(1) == 1)
        #expect(try Self.validateMaxOpenFiles(5) == 5)
        #expect(throws: ValidationError.invalidArg) { try Self.validateMaxOpenFiles(0) }
        #expect(throws: ValidationError.invalidArg) { try Self.validateMaxOpenFiles(-1) }
        #expect(throws: ValidationError.invalidArg) {
            try Self.validateMaxOpenFiles(Int(UInt32.max) + 1)
        }
    }

    private enum Kind {
        case spiffs, littlefs, fat
    }

    /// Mirrors the SPIFFS read-only guard in `FileSystem.mount`.
    private static func validateReadOnly(kind: Kind, readOnly: Bool) throws(ValidationError) {
        if kind == .spiffs && readOnly {
            throw .invalidArg
        }
    }

    @Test("SPIFFS rejects read-only mounts while LittleFS and FAT accept them")
    func spiffsReadOnly() {
        #expect(throws: ValidationError.invalidArg) {
            try Self.validateReadOnly(kind: .spiffs, readOnly: true)
        }
        #expect(throws: Never.self) { try Self.validateReadOnly(kind: .spiffs, readOnly: false) }
        #expect(throws: Never.self) { try Self.validateReadOnly(kind: .littlefs, readOnly: true) }
        #expect(throws: Never.self) { try Self.validateReadOnly(kind: .fat, readOnly: true) }
    }

    @Test("Block device release refuses while mounted and unmount releases the mount")
    func blockDeviceMountTracking() throws {
        let stack = StackModel()
        try stack.mountFat()
        #expect(throws: ValidationError.invalidState) { try stack.release() }
        #expect(stack.handle != nil)
        try stack.unmount()
        #expect(stack.liveMounts == 0)
        try stack.release()
        #expect(stack.handle == nil)
        // Idempotent after release.
        #expect(throws: Never.self) { try stack.release() }
        // Mounting after release fails with invalidState.
        #expect(throws: ValidationError.invalidState) { try stack.mountFat() }
    }

    @Test("Unmount treats already-unmounted VFS state as success and decrements once")
    func alreadyUnmountedTracking() throws {
        let stack = StackModel()
        try stack.mountFat()
        try stack.unmount(alreadyUnmounted: true)
        #expect(stack.liveMounts == 0)
        try stack.release()
        #expect(stack.handle == nil)
    }
}
