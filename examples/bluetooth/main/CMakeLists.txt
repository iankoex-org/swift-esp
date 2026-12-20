# ESP-IDF integration for the Swift BLE advertising demo built with swift-esp.
#
#   eim shell v6.1.1
#   idf.py set-target esp32c6
#   idf.py build flash monitor

idf_component_register(
    SRCS /dev/null
    PRIV_INCLUDE_DIRS "."
    REQUIRES bt nvs_flash log
)

include("${CMAKE_CURRENT_LIST_DIR}/../../../cmake/swift-esp.cmake")
swift_esp_configure(${COMPONENT_LIB} ARCHIVE BluetoothAdvertising)

# Pull the BT controller/host and GAP/GATTS/NVS objects out of the component
# archives when they are scanned; the Swift archive is appended last by IDF.
target_link_options(${COMPONENT_LIB} INTERFACE
    "-Wl,--undefined=esp_bt_controller_init"
    "-Wl,--undefined=esp_bt_controller_enable"
    "-Wl,--undefined=esp_bt_controller_disable"
    "-Wl,--undefined=esp_bt_controller_deinit"
    "-Wl,--undefined=esp_bluedroid_init"
    "-Wl,--undefined=esp_bluedroid_enable"
    "-Wl,--undefined=esp_bluedroid_disable"
    "-Wl,--undefined=esp_bluedroid_deinit"
    "-Wl,--undefined=esp_ble_gatts_register_callback"
    "-Wl,--undefined=esp_ble_gap_register_callback"
    "-Wl,--undefined=esp_ble_gatt_set_local_mtu"
    "-Wl,--undefined=esp_ble_gap_set_device_name"
    "-Wl,--undefined=esp_ble_gap_config_adv_data"
    "-Wl,--undefined=esp_ble_gap_start_advertising"
    "-Wl,--undefined=esp_ble_gap_stop_advertising"
    "-Wl,--undefined=nvs_flash_init"
    "-Wl,--undefined=nvs_flash_erase"
    "-Wl,--undefined=nvs_flash_deinit"
)
