# ESP-IDF integration for the SwiftPM blink app built with the swift-esp SDK.
# The Swift code lives in this directory's Package.swift; ESP-IDF supplies
# FreeRTOS, the RMT driver, the GPIO driver and the final link.
#
#   eim shell v6.1.1
#   idf.py set-target esp32c6
#   idf.py build flash monitor

idf_component_register(
    SRCS /dev/null           # no C sources; everything comes from the Swift package
    PRIV_INCLUDE_DIRS "."
    REQUIRES esp_driver_rmt esp_driver_gpio log
)

include("${CMAKE_CURRENT_LIST_DIR}/../../../cmake/swift-esp.cmake")
swift_esp_configure(${COMPONENT_LIB} ARCHIVE Blink)

# IDF links component archives before `main`, while the Swift archive is
# appended last. A static linker scans left-to-right, so the Swift archive's
# references into the RMT/GPIO drivers would go unresolved. Group the Swift
# archive with those driver archives so the linker can iterate until resolved.
target_link_libraries(${COMPONENT_LIB}
    "-Wl,--start-group"
    "$<TARGET_FILE:__idf_esp_driver_rmt>"
    "$<TARGET_FILE:__idf_esp_driver_gpio>"
    "$<TARGET_FILE:__idf_esp_hal_rmt>"
    "$<TARGET_FILE:__idf_esp_hal_gpio>"
    "-Wl,--end-group"
)
