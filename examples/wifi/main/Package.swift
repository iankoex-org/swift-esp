// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "WiFiScanner",
    platforms: [.macOS(.v13)],
    products: [.library(name: "WiFiScanner", type: .static, targets: ["WiFiScanner"])],
    dependencies: [.package(name: "swift-esp", path: "../../..")],
    targets: [
        .target(
            name: "WiFiScanner",
            dependencies: [
                .product(name: "ESPWiFi", package: "swift-esp"),
                .product(name: "ESPCore", package: "swift-esp"),
            ]
        )
    ]
)
