// swift-tools-version: 6.3
// Swift bindings and tooling for ESP32 (RISC-V) development.
//
// Naming:
//   C targets     C + ESP + component   (CESPIDF, CESPGPIO, CESPWiFi, ...)
//   Swift modules ESP + component       (ESPIDF, ESPGPIO, ESPWiFi, ...)
// The C targets hold the Clang modules and stay internal. High-level modules
// own the natural ESP* names for applications; the remaining raw re-export
// modules are legacy/internal, and ESPIDF is the optional raw escape hatch.
//
// Build: swift build -c release --swift-sdk swift-6.4.4_esp32c6-idf6.1.1-0.1.5 --build-system native
// (see sdk/ and README.md for the Swift SDK bundle setup)

import PackageDescription

let package = Package(
    name: "swift-esp",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ESPIDF", targets: ["ESPIDF"]),
        .library(name: "ESPGPIO", targets: ["ESPGPIO"]),
        .library(name: "ESPI2C", targets: ["ESPI2C"]),
        .library(name: "ESPSPI", targets: ["ESPSPI"]),
        .library(name: "ESPUART", targets: ["ESPUART"]),
        .library(name: "ESPLEDC", targets: ["ESPLEDC"]),
        .library(name: "ESPADC", targets: ["ESPADC"]),
        .library(name: "ESPWiFi", targets: ["ESPWiFi"]),
        .library(name: "ESPSockets", targets: ["ESPSockets"]),
        .library(name: "ESPHTTP", targets: ["ESPHTTP"]),
        .library(name: "ESP802154", targets: ["ESP802154"]),
        .library(name: "ESPBluetooth", targets: ["ESPBluetooth"]),
        .library(name: "ESPHID", targets: ["ESPHID"]),
        .library(name: "ESPCxx", targets: ["ESPCxx"]),
        .library(name: "ESPCore", targets: ["ESPCore"]),
        .library(name: "ESPStorage", targets: ["ESPStorage"]),
        .library(name: "ESPPeripherals", targets: ["ESPPeripherals"]),
        .library(name: "ESPNetwork", targets: ["ESPNetwork"]),
    ],
    targets: [
        // MARK: Legacy raw re-export modules (internal; examples use high-level modules)

        .target(name: "ESPIDF", dependencies: ["CESPIDF", "CESPShims"], path: "Sources/ESPIDF"),
        .target(name: "ESPGPIO", dependencies: ["CESPGPIO"], path: "Sources/ESPGPIO"),
        .target(name: "ESPI2C", dependencies: ["CESPI2C"], path: "Sources/ESPI2C"),
        .target(name: "ESPSPI", dependencies: ["CESPSPI"], path: "Sources/ESPSPI"),
        .target(name: "ESPUART", dependencies: ["CESPUART"], path: "Sources/ESPUART"),
        .target(name: "ESPLEDC", dependencies: ["CESPLEDC"], path: "Sources/ESPLEDC"),
        .target(name: "ESPADC", dependencies: ["CESPADC"], path: "Sources/ESPADC"),
        .target(name: "ESPSockets", dependencies: ["CESPSockets"], path: "Sources/ESPSockets"),
        .target(name: "ESPHTTP", dependencies: ["CESPHTTP"], path: "Sources/ESPHTTP"),
        .target(name: "ESP802154", dependencies: ["CESP802154"], path: "Sources/ESP802154"),
        .target(name: "ESPHID", dependencies: ["CESPHID"], path: "Sources/ESPHID"),
        .target(name: "ESPCxx", dependencies: ["CESPCxx"], path: "Sources/ESPCxx"),

        // MARK: Raw C targets (Clang modules over ESP-IDF headers)

        .target(name: "CESPIDF", path: "Sources/CESPIDF"),
        .target(name: "CESPShims", path: "Sources/CESPShims"),
        .target(name: "CESPStorage", path: "Sources/CESPStorage"),
        .target(name: "CESPGPIO", path: "Sources/CESPGPIO"),
        .target(name: "CESPRMT", path: "Sources/CESPRMT"),
        .target(name: "CESPGPTIMER", path: "Sources/CESPGPTIMER"),
        .target(name: "CESPSDM", path: "Sources/CESPSDM"),
        .target(name: "CESPTSENS", path: "Sources/CESPTSENS"),
        .target(name: "CESPI2C", path: "Sources/CESPI2C"),
        .target(name: "CESPI2S", path: "Sources/CESPI2S"),
        .target(name: "CESPSPI", path: "Sources/CESPSPI"),
        .target(name: "CESPUART", path: "Sources/CESPUART"),
        .target(name: "CESPLEDC", path: "Sources/CESPLEDC"),
        .target(name: "CESPADC", path: "Sources/CESPADC"),
        .target(name: "CESPWiFi", path: "Sources/CESPWiFi"),
        .target(name: "CESPSockets", path: "Sources/CESPSockets"),
        .target(name: "CESPHTTP", path: "Sources/CESPHTTP"),
        .target(name: "CESP802154", path: "Sources/CESP802154"),
        .target(name: "CESPNetwork", path: "Sources/CESPNetwork"),
        .target(name: "CESPBluetooth", path: "Sources/CESPBluetooth"),
        .target(name: "CESPHID", path: "Sources/CESPHID"),
        .target(name: "CESPCxx", path: "Sources/CESPCxx"),

        // MARK: Core support

        .target(
            name: "ESPCore",
            dependencies: ["CESPIDF", "CESPShims"],
            path: "Sources/ESPCore"
        ),

        // MARK: High-level APIs (natural module names; no raw C names in the public surface)

        .target(
            name: "ESPPeripherals",
            dependencies: ["CESPRMT", "CESPLEDC", "CESPGPTIMER", "CESPSDM", "CESPTSENS", "CESPI2S", "CESPUART", "ESPCore"],
            path: "Sources/ESPPeripherals"
        ),
        .target(
            name: "ESPWiFi",
            dependencies: ["CESPWiFi", "ESPCore", "ESPStorage"],
            path: "Sources/ESPWiFi"
        ),
        .target(
            name: "ESPBluetooth",
            dependencies: ["CESPBluetooth", "ESPCore", "ESPStorage"],
            path: "Sources/ESPBluetooth"
        ),
        .target(
            name: "ESPNetwork",
            dependencies: ["CESPNetwork", "ESPCore", "ESPWiFi"],
            path: "Sources/ESPNetwork"
        ),
        .target(
            name: "ESPStorage",
            dependencies: ["CESPIDF", "CESPShims", "CESPStorage", "ESPCore"],
            path: "Sources/ESPStorage"
        ),
    ],
    swiftLanguageModes: [.v6]
)
