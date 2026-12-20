import ESPCore
import ESPPeripherals

/// Blinks the on-board WS2812 RGB LED on GPIO 8 of the ESP32-C6-DevKitC-1
/// through the high-level `ESPPeripherals` API.
@_cdecl("app_main")
func app_main() {
    let logger = Logger(label: "blink")
    let led: AddressableLED
    do {
        led = try AddressableLED(gpio: 8)
    } catch {
        logger.error("Failed to configure addressable LED on GPIO 8")
        return
    }
    logger.info("blink: WS2812 ready on GPIO 8")

    let red = RGBColor(red: 64, green: 0, blue: 0)
    let green = RGBColor(red: 0, green: 64, blue: 0)
    let blue = RGBColor(red: 0, green: 0, blue: 64)

    var step = 0
    while true {
        do {
            switch step % 4 {
                case 0:
                    try led.setColor(red)
                    logger.info("red")
                case 1:
                    try led.setColor(green)
                    logger.info("green")
                case 2:
                    try led.setColor(blue)
                    logger.info("blue")
                default:
                    try led.turnOff()
                    logger.info("off")
            }
        } catch {
            logger.error("Failed to update the addressable LED")
            return
        }
        step += 1
        ESP.delay(milliseconds: 500)
    }
}
