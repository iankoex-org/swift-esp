import ESPCore
import ESPWiFi

/// Scans for nearby access points through the high-level `ESPWiFi` API every
/// five seconds, logging SSID, RSSI and primary channel.
@_cdecl("app_main")
func app_main() {
    let logger = Logger(label: "wifi")
    let scanner = WirelessScanner()

    logger.info("wifi: scanning every 5s")

    while true {
        do {
            let accessPoints = try scanner.scan()
            logger.info("found \(accessPoints.count) access points")
            for accessPoint in accessPoints {
                logger.info("\(accessPoint.ssid)  rssi=\(accessPoint.rssi)  ch=\(accessPoint.channel)")
            }
        } catch {
            logger.error("scan failed")
        }
        ESP.delay(milliseconds: 5000)
    }
}
