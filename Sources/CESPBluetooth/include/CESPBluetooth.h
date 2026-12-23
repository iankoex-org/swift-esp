// CESPBluetooth — Bluetooth (Bluedroid) bindings for ESP-IDF.
//
// The headers are vendored by `sdk/swift-esp bundle`. esp_bt.h contains a relative
// include into the BT controller tree; the bundle preserves that layout and
// the compiler wrapper adds the matching search root.

#ifndef CESP_BLUETOOTH_H
#define CESP_BLUETOOTH_H

#include <stddef.h>
#include <stdint.h>

#include "esp_bt.h"
#include "esp_bt_main.h"
#include "esp_gap_ble_api.h"
#include "esp_gatt_common_api.h"
#include "esp_gatt_defs.h"
#include "esp_gattc_api.h"
#include "esp_gatts_api.h"

// BT_CONTROLLER_INIT_CONFIG_DEFAULT() is a function-like macro the
// ClangImporter cannot expand. Expose it as an ordinary function.
static inline esp_bt_controller_config_t shim_bt_controller_init_config_default(void) {
    esp_bt_controller_config_t config = BT_CONTROLLER_INIT_CONFIG_DEFAULT();
    return config;
}

// Fixed-name helper so the demo does not need Swift-to-C string bridging.
static inline esp_err_t shim_ble_set_default_device_name(void) {
    return esp_ble_gap_set_device_name("Swift-ESP");
}

// Sets the GAP device name from a Swift byte array without requiring Swift
// string-to-C-string bridging. The name must be shorter than 32 bytes.
static inline esp_err_t shim_ble_set_device_name_bytes(const uint8_t *name, size_t length) {
    if (name == NULL || length == 0 || length >= 32) {
        return ESP_ERR_INVALID_ARG;
    }
    char buffer[32];
    for (size_t i = 0; i < length; i++) {
        buffer[i] = (char)name[i];
    }
    buffer[length] = '\0';
    return esp_ble_gap_set_device_name(buffer);
}

// ---- Extended / periodic advertising helpers --------------------------

// Creates a static random address and assigns it to the extended
// advertising instance. Wraps esp_ble_gap_addr_create_static, whose
// esp_bd_addr_t array parameter is awkward to pass from Swift.
static inline esp_err_t shim_ble_gap_ext_adv_create_and_set_random_address(uint8_t instance) {
    esp_bd_addr_t rand_addr;
    esp_err_t err = esp_ble_gap_addr_create_static(rand_addr);
    if (err != ESP_OK) {
        return err;
    }
    return esp_ble_gap_ext_adv_set_rand_addr(instance, rand_addr);
}

// Sets raw periodic advertising data with a fixed (instance, data, length)
// argument order. Hides the CONFIG_BT_BLE_FEAT_PERIODIC_ADV_ENH signature
// change, which adds an only_update_did parameter.
static inline esp_err_t shim_ble_gap_config_periodic_adv_data_raw(uint8_t instance,
                                                                  const uint8_t *data,
                                                                  uint16_t length) {
#if (CONFIG_BT_BLE_FEAT_PERIODIC_ADV_ENH)
    return esp_ble_gap_config_periodic_adv_data_raw(instance, length, data, false);
#else
    return esp_ble_gap_config_periodic_adv_data_raw(instance, length, data);
#endif
}

// Starts periodic advertising for an instance without ADI fields. Hides the
// CONFIG_BT_BLE_FEAT_PERIODIC_ADV_ENH signature change, which adds an
// include_adi parameter.
static inline esp_err_t shim_ble_gap_periodic_adv_start(uint8_t instance) {
#if (CONFIG_BT_BLE_FEAT_PERIODIC_ADV_ENH)
    return esp_ble_gap_periodic_adv_start(instance, false);
#else
    return esp_ble_gap_periodic_adv_start(instance);
#endif
}

// ---- GATT attribute table builder -------------------------------------
//
// Bluedroid deep-copies only the esp_gatts_attr_db_t array; the UUID and value
// pointers inside each entry must stay valid until the stack has consumed the
// table. This builder owns the table and every buffer it references, and
// exposes a small step-by-step API that is easy to drive from Swift without
// arrays of C structs in the Swift public module.

typedef struct shim_ble_gatt_table shim_ble_gatt_table_t;

// Creates an empty table builder. Returns NULL on allocation failure.
shim_ble_gatt_table_t *shim_ble_gatt_table_create(void);

// Releases the table and all buffers it owns.
void shim_ble_gatt_table_destroy(shim_ble_gatt_table_t *table);

// Sets the single primary service declaration. `uuid` is in Bluetooth wire
// (little-endian) order and has length 2 or 16.
esp_err_t shim_ble_gatt_table_set_service(shim_ble_gatt_table_t *table,
                                          const uint8_t *uuid,
                                          uint8_t uuid_length);

// Appends a characteristic declaration, value attribute and (for notify or
// indicate) a CCCD. `uuid` is in wire order (2 or 16 bytes). `properties` uses
// ESP_GATT_CHAR_PROP_BIT_* bits; `permissions` uses ESP_GATT_PERM_* bits.
esp_err_t shim_ble_gatt_table_add_characteristic(shim_ble_gatt_table_t *table,
                                                 const uint8_t *uuid,
                                                 uint8_t uuid_length,
                                                 uint16_t properties,
                                                 uint16_t permissions,
                                                 uint16_t maximum_length,
                                                 const uint8_t *value,
                                                 uint16_t value_length);

// Number of entries in the attribute table (for the expected handle count).
uint16_t shim_ble_gatt_table_entry_count(const shim_ble_gatt_table_t *table);

// Calls esp_ble_gatts_create_attr_tab() with the built table.
esp_err_t shim_ble_gatt_table_register(shim_ble_gatt_table_t *table,
                                       esp_gatt_if_t gatts_if,
                                       uint8_t service_instance);

// Records the handles reported by ESP_GATTS_CREAT_ATTR_TAB_EVT.
esp_err_t shim_ble_gatt_table_record_handles(shim_ble_gatt_table_t *table,
                                             const uint16_t *handles,
                                             uint16_t count);

// Handle of the primary service declaration (valid after handles recorded).
uint16_t shim_ble_gatt_table_service_handle(const shim_ble_gatt_table_t *table);

// Handle of the characteristic value attribute at `characteristic_index`.
uint16_t shim_ble_gatt_table_value_handle(const shim_ble_gatt_table_t *table,
                                          size_t characteristic_index);

// Handle of the CCCD for the characteristic at `characteristic_index`, or 0
// when the characteristic is neither notify nor indicate.
uint16_t shim_ble_gatt_table_cccd_handle(const shim_ble_gatt_table_t *table,
                                         size_t characteristic_index);

// ---- GATT server helpers ----------------------------------------------

// Sends a GATT response with no attribute value (write/execute responses).
esp_err_t shim_ble_gatts_send_response(esp_gatt_if_t gatts_if,
                                       uint16_t conn_id,
                                       uint32_t trans_id,
                                       esp_gatt_status_t status);

// Sends a GATT response carrying an attribute value (read and prepare-write
// responses).
esp_err_t shim_ble_gatts_send_value_response(esp_gatt_if_t gatts_if,
                                             uint16_t conn_id,
                                             uint32_t trans_id,
                                             esp_gatt_status_t status,
                                             uint16_t handle,
                                             uint16_t offset,
                                             const uint8_t *value,
                                             uint16_t length);

// Copies the peer address from a GATTS connect callback parameter.
void shim_ble_gatts_connect_address(const esp_ble_gatts_cb_param_t *param, uint8_t *out);

// Copies the peer address from a GATTS disconnect callback parameter.
void shim_ble_gatts_disconnect_address(const esp_ble_gatts_cb_param_t *param, uint8_t *out);

#endif /* CESP_BLUETOOTH_H */
