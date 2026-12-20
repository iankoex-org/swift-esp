# ESP-IDF integration for a SwiftPM app built with a swift-esp SDK bundle.
#
#   eim shell v6.1.1
#   idf.py set-target esp32c6
#   idf.py build flash monitor
#
# Add the IDF components used by the app to REQUIRES (for example
# esp_driver_rmt, esp_wifi, bt). If a component's symbols are not pulled
# automatically, add a linker flag such as -Wl,--undefined=<symbol> or a
# linker group; see the repository examples.

idf_component_register(
    SRCS /dev/null           # no C sources; everything comes from the Swift package
    PRIV_INCLUDE_DIRS "."
    REQUIRES log
)

include("${CMAKE_CURRENT_LIST_DIR}/../cmake/swift-esp.cmake")

# The SDK bundle is discovered from the installed bundles for the current
# Swift toolchain and IDF_TARGET. Override with -DSWIFT_SDK_ID=<id> if needed.
swift_esp_configure(${COMPONENT_LIB} ARCHIVE App)
