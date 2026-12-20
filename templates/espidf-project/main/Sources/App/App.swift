import ESPCore

@_cdecl("app_main")
func app_main() {
    let logger = Logger(label: "app")
    logger.info("boot")

    while true {
        ESP.delay(milliseconds: 1000)
    }
}
