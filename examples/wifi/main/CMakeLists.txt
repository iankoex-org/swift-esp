# ESP-IDF integration for the Swift Wi-Fi scanner built with swift-esp.
#
#   eim shell v6.1.1
#   idf.py set-target esp32c6
#   idf.py build flash monitor

idf_component_register(
    SRCS /dev/null
    PRIV_INCLUDE_DIRS "."
    REQUIRES esp_wifi esp_event esp_netif nvs_flash log
)

include("${CMAKE_CURRENT_LIST_DIR}/../../../cmake/swift-esp.cmake")
swift_esp_configure(${COMPONENT_LIB} ARCHIVE WiFiScanner)

# Force the Wi-Fi/netif/event/NVS entry points into the link while the
# component archives are scanned; the Swift archive itself is appended last
# by IDF.
target_link_options(${COMPONENT_LIB} INTERFACE
    "-Wl,--undefined=esp_wifi_init"
    "-Wl,--undefined=esp_wifi_set_mode"
    "-Wl,--undefined=esp_wifi_start"
    "-Wl,--undefined=esp_wifi_stop"
    "-Wl,--undefined=esp_wifi_deinit"
    "-Wl,--undefined=esp_wifi_scan_start"
    "-Wl,--undefined=esp_wifi_scan_get_ap_num"
    "-Wl,--undefined=esp_wifi_scan_get_ap_records"
    "-Wl,--undefined=esp_wifi_clear_ap_list"
    "-Wl,--undefined=esp_netif_init"
    "-Wl,--undefined=esp_netif_create_default_wifi_sta"
    "-Wl,--undefined=esp_netif_destroy_default_wifi"
    "-Wl,--undefined=esp_event_loop_create_default"
    "-Wl,--undefined=esp_event_loop_delete_default"
    "-Wl,--undefined=nvs_flash_init"
    "-Wl,--undefined=nvs_flash_erase"
    "-Wl,--undefined=nvs_flash_deinit"
    "-Wl,--undefined=g_wifi_default_wpa_crypto_funcs"
)
