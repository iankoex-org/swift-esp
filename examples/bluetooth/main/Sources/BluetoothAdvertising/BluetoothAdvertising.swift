import ESPBluetooth
import ESPCore

/// Starts a BLE peripheral that advertises as "Swift-ESP" through the
/// high-level `ESPBluetooth` API.
@_cdecl("app_main")
func app_main() {
    let logger = Logger(label: "ble")
    do {
        let advertiser = try BluetoothAdvertiser(name: "Swift-ESP")
        logger.info("BLE starting advertising as Swift-ESP")
        try advertiser.start()
        logger.info("BLE advertising as Swift-ESP")
        while true {
            ESP.delay(milliseconds: 1000)
        }
    } catch {
        logger.error("BLE advertising failed")
    }
}
