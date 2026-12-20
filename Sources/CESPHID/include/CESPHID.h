// CESPHID — Bluetooth HID-over-GATT device bindings for ESP-IDF.
//
// Headers are vendored into the SDK bundle from IDF's `esp_hid` component.

#ifndef CESP_HID_H
#define CESP_HID_H

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "esp_err.h"
#include "esp_gap_ble_api.h"
#include "esp_gatts_api.h"
#include "esp_hid_common.h"
#include "esp_hidd.h"
#include "esp_hidd_gatts.h"

// Format the peer address from an ESP_GATTS_CONNECT_EVT callback parameter.
static inline bool shim_ble_hid_format_gatts_connect_addr(
    const esp_ble_gatts_cb_param_t *param, char *buffer, size_t buffer_len) {
    if (param == NULL) return false;
    const uint8_t *b = param->connect.remote_bda;
    snprintf(buffer, buffer_len, "%02X:%02X:%02X:%02X:%02X:%02X",
             b[5], b[4], b[3], b[2], b[1], b[0]);
    return true;
}

// Set the BLE advertised name used by the HID example.
static inline esp_err_t shim_ble_hid_set_device_name(void) {
    return esp_ble_gap_set_device_name("Swift-ESP HID");
}

// Configure bonding/security parameters so iOS can pair with the HID device.
static inline esp_err_t shim_ble_hid_configure_security(void) {
    esp_ble_auth_req_t auth_req = ESP_LE_AUTH_BOND;
    esp_ble_io_cap_t iocap = ESP_IO_CAP_NONE;
    uint8_t key_size = 16;
    uint8_t init_key = ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK;
    uint8_t rsp_key = ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK;
    esp_err_t err;

    err = esp_ble_gap_set_security_param(
        ESP_BLE_SM_AUTHEN_REQ_MODE, &auth_req, sizeof(uint8_t));
    if (err != ESP_OK) return err;
    err = esp_ble_gap_set_security_param(
        ESP_BLE_SM_IOCAP_MODE, &iocap, sizeof(uint8_t));
    if (err != ESP_OK) return err;
    err = esp_ble_gap_set_security_param(
        ESP_BLE_SM_MAX_KEY_SIZE, &key_size, sizeof(uint8_t));
    if (err != ESP_OK) return err;
    err = esp_ble_gap_set_security_param(
        ESP_BLE_SM_SET_INIT_KEY, &init_key, sizeof(uint8_t));
    if (err != ESP_OK) return err;
    return esp_ble_gap_set_security_param(
        ESP_BLE_SM_SET_RSP_KEY, &rsp_key, sizeof(uint8_t));
}

// Advertise as a generic HID keyboard (appearance 0x03C1, HID service 0x1812).
// The advertising packet carries flags + UUID + appearance; the local name and
// TX power go in the scan response so both fit in the 31-byte legacy payload.
static inline esp_err_t shim_ble_hid_config_adv_data(void) {
    static const uint8_t hidd_service_uuid128[] = {
        0xfb, 0x34, 0x9b, 0x5f, 0x80, 0x00, 0x00, 0x80,
        0x00, 0x10, 0x00, 0x00, 0x12, 0x18, 0x00, 0x00,
    };
    esp_err_t err;

    esp_ble_adv_data_t adv = {0};
    adv.set_scan_rsp = false;
    adv.include_name = false;
    adv.include_txpower = false;
    adv.appearance = ESP_HID_APPEARANCE_KEYBOARD;
    adv.service_uuid_len = sizeof(hidd_service_uuid128);
    adv.p_service_uuid = (uint8_t *)hidd_service_uuid128;
    adv.flag = ESP_BLE_ADV_FLAG_GEN_DISC | ESP_BLE_ADV_FLAG_BREDR_NOT_SPT;
    err = esp_ble_gap_config_adv_data(&adv);
    if (err != ESP_OK) return err;

    esp_ble_adv_data_t scan_rsp = {0};
    scan_rsp.set_scan_rsp = true;
    scan_rsp.include_name = true;
    scan_rsp.include_txpower = true;
    scan_rsp.appearance = ESP_HID_APPEARANCE_KEYBOARD;
    scan_rsp.flag = ESP_BLE_ADV_FLAG_GEN_DISC | ESP_BLE_ADV_FLAG_BREDR_NOT_SPT;
    return esp_ble_gap_config_adv_data(&scan_rsp);
}

static inline esp_err_t shim_ble_hid_start_advertising(void) {
    esp_ble_adv_params_t params = {0};
    params.adv_int_min = ESP_BLE_GAP_ADV_ITVL_MS(20);
    params.adv_int_max = ESP_BLE_GAP_ADV_ITVL_MS(30);
    params.adv_type = ADV_TYPE_IND;
    params.own_addr_type = BLE_ADDR_TYPE_PUBLIC;
    params.channel_map = ADV_CHNL_ALL;
    params.adv_filter_policy = ADV_FILTER_ALLOW_SCAN_ANY_CON_ANY;
    return esp_ble_gap_start_advertising(&params);
}

// Accept a peer's security request during HID pairing.
static inline esp_err_t shim_ble_hid_accept_security_req(
    esp_ble_gap_cb_param_t *param) {
    return esp_ble_gap_security_rsp(param->ble_security.ble_req.bd_addr, true);
}

// Authentication-complete helpers for logging the connected peer.
static inline bool shim_ble_hid_auth_succeeded(
    const esp_ble_gap_cb_param_t *param) {
    return param->ble_security.auth_cmpl.success;
}

static inline void shim_ble_hid_format_auth_addr(
    const esp_ble_gap_cb_param_t *param, char *buffer, size_t buffer_len) {
    const uint8_t *b = param->ble_security.auth_cmpl.bd_addr;
    snprintf(buffer, buffer_len, "%02X:%02X:%02X:%02X:%02X:%02X",
             b[5], b[4], b[3], b[2], b[1], b[0]);
}

// Standard boot-keyboard HID report map (Report ID 1, 8-byte input report).
static const uint8_t swift_esp_hid_keyboard_report_map[] = {
    0x05, 0x01,  // Usage Page (Generic Desktop Ctrls)
    0x09, 0x06,  // Usage (Keyboard)
    0xA1, 0x01,  // Collection (Application)
    0x85, 0x01,  //   Report ID (1)
    0x05, 0x07,  //   Usage Page (Kbrd/Keypad)
    0x19, 0xE0,  //   Usage Minimum (0xE0)
    0x29, 0xE7,  //   Usage Maximum (0xE7)
    0x15, 0x00,  //   Logical Minimum (0)
    0x25, 0x01,  //   Logical Maximum (1)
    0x75, 0x01,  //   Report Size (1)
    0x95, 0x08,  //   Report Count (8)
    0x81, 0x02,  //   Input (Data,Var,Abs)
    0x95, 0x01,  //   Report Count (1)
    0x75, 0x08,  //   Report Size (8)
    0x81, 0x03,  //   Input (Const,Var,Abs)
    0x95, 0x05,  //   Report Count (5)
    0x75, 0x01,  //   Report Size (1)
    0x05, 0x08,  //   Usage Page (LEDs)
    0x19, 0x01,  //   Usage Minimum (Num Lock)
    0x29, 0x05,  //   Usage Maximum (Kana)
    0x91, 0x02,  //   Output (Data,Var,Abs)
    0x95, 0x01,  //   Report Count (1)
    0x75, 0x03,  //   Report Size (3)
    0x91, 0x03,  //   Output (Const,Var,Abs)
    0x95, 0x05,  //   Report Count (5)
    0x75, 0x08,  //   Report Size (8)
    0x15, 0x00,  //   Logical Minimum (0)
    0x25, 0x65,  //   Logical Maximum (101)
    0x05, 0x07,  //   Usage Page (Kbrd/Keypad)
    0x19, 0x00,  //   Usage Minimum (0x00)
    0x29, 0x65,  //   Usage Maximum (0x65)
    0x81, 0x00,  //   Input (Data,Array,Abs)
    0xC0,        // End Collection
};

// Initialize the HID-over-GATT keyboard device (config strings and report map
// are copied by esp_hidd_dev_init).
static inline esp_err_t shim_ble_hid_device_init(
    esp_event_handler_t callback, esp_hidd_dev_t **dev_out) {
    static esp_hid_raw_report_map_t report_map = {
        .data = swift_esp_hid_keyboard_report_map,
        .len = sizeof(swift_esp_hid_keyboard_report_map),
    };
    static esp_hid_device_config_t config = {
        .vendor_id = 0x16C0,
        .product_id = 0x05DF,
        .version = 0x0100,
        .device_name = "Swift-ESP HID",
        .manufacturer_name = "swift-esp",
        .serial_number = "1234567890",
        .report_maps = &report_map,
        .report_maps_len = 1,
    };
    return esp_hidd_dev_init(&config, ESP_HID_TRANSPORT_BLE, callback, dev_out);
}

#endif /* CESP_HID_H */
