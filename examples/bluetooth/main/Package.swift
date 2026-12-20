// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "BluetoothAdvertising",
    platforms: [.macOS(.v13)],
    products: [.library(name: "BluetoothAdvertising", type: .static, targets: ["BluetoothAdvertising"])],
    dependencies: [.package(name: "swift-esp", path: "../../..")],
    targets: [
        .target(
            name: "BluetoothAdvertising",
            dependencies: [
                .product(name: "ESPBluetooth", package: "swift-esp"),
                .product(name: "ESPCore", package: "swift-esp"),
            ]
        )
    ]
)
