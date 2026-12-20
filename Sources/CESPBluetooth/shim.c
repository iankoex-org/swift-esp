// CESPBluetooth — non-inline helpers for Bluedroid GATT attribute tables and
// GATT responses. See CESPBluetooth.h for the API contract.

#include "CESPBluetooth.h"

#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#define SHIM_BLE_GATT_MAX_CHARACTERISTICS 8
#define SHIM_BLE_GATT_MAX_ENTRIES (1 + 3 * SHIM_BLE_GATT_MAX_CHARACTERISTICS)
#define SHIM_BLE_GATT_MAX_BUFFERS (1 + 4 * SHIM_BLE_GATT_MAX_CHARACTERISTICS)

static const uint8_t shim_uuid_primary_service[2] = {0x00, 0x28};  // 0x2800 LE
static const uint8_t shim_uuid_characteristic_declaration[2] = {0x03, 0x28};  // 0x2803 LE
static const uint8_t shim_uuid_client_characteristic_configuration[2] = {0x02, 0x29};  // 0x2902 LE

struct shim_ble_gatt_table {
    esp_gatts_attr_db_t entries[SHIM_BLE_GATT_MAX_ENTRIES];
    uint16_t entry_count;
    uint8_t characteristic_count;
    bool has_service;
    uint16_t value_indices[SHIM_BLE_GATT_MAX_CHARACTERISTICS];
    uint16_t cccd_indices[SHIM_BLE_GATT_MAX_CHARACTERISTICS];
    bool has_cccd[SHIM_BLE_GATT_MAX_CHARACTERISTICS];
    uint16_t value_handles[SHIM_BLE_GATT_MAX_CHARACTERISTICS];
    uint16_t cccd_handles[SHIM_BLE_GATT_MAX_CHARACTERISTICS];
    uint16_t service_handle;
    void *buffers[SHIM_BLE_GATT_MAX_BUFFERS];
    size_t buffer_count;
};

static void *shim_table_alloc(shim_ble_gatt_table_t *table, size_t size) {
    if (table == NULL || table->buffer_count >= SHIM_BLE_GATT_MAX_BUFFERS) {
        return NULL;
    }
    if (size == 0) {
        size = 1;
    }
    void *buffer = calloc(1, size);
    if (buffer != NULL) {
        table->buffers[table->buffer_count++] = buffer;
    }
    return buffer;
}

shim_ble_gatt_table_t *shim_ble_gatt_table_create(void) {
    return (shim_ble_gatt_table_t *)calloc(1, sizeof(shim_ble_gatt_table_t));
}

void shim_ble_gatt_table_destroy(shim_ble_gatt_table_t *table) {
    if (table == NULL) {
        return;
    }
    for (size_t i = 0; i < table->buffer_count; i++) {
        free(table->buffers[i]);
    }
    free(table);
}

esp_err_t shim_ble_gatt_table_set_service(shim_ble_gatt_table_t *table,
                                          const uint8_t *uuid,
                                          uint8_t uuid_length) {
    if (table == NULL || uuid == NULL || table->has_service ||
        (uuid_length != 2 && uuid_length != 16)) {
        return ESP_ERR_INVALID_ARG;
    }
    uint8_t *service_value = (uint8_t *)shim_table_alloc(table, uuid_length);
    if (service_value == NULL) {
        return ESP_ERR_NO_MEM;
    }
    memcpy(service_value, uuid, uuid_length);

    table->entries[0] = (esp_gatts_attr_db_t){
        .attr_control = {.auto_rsp = ESP_GATT_AUTO_RSP},
        .att_desc = {
            .uuid_length = ESP_UUID_LEN_16,
            .uuid_p = (uint8_t *)shim_uuid_primary_service,
            .perm = ESP_GATT_PERM_READ,
            .max_length = uuid_length,
            .length = uuid_length,
            .value = service_value,
        },
    };
    table->entry_count = 1;
    table->has_service = true;
    return ESP_OK;
}

esp_err_t shim_ble_gatt_table_add_characteristic(shim_ble_gatt_table_t *table,
                                                 const uint8_t *uuid,
                                                 uint8_t uuid_length,
                                                 uint16_t properties,
                                                 uint16_t permissions,
                                                 uint16_t maximum_length,
                                                 const uint8_t *value,
                                                 uint16_t value_length) {
    if (table == NULL || uuid == NULL || !table->has_service ||
        table->characteristic_count >= SHIM_BLE_GATT_MAX_CHARACTERISTICS ||
        (uuid_length != 2 && uuid_length != 16) ||
        maximum_length == 0 || maximum_length > ESP_GATT_MAX_ATTR_LEN ||
        value_length > maximum_length ||
        (value == NULL && value_length > 0)) {
        return ESP_ERR_INVALID_ARG;
    }
    if (table->entry_count + 3 > SHIM_BLE_GATT_MAX_ENTRIES) {
        return ESP_ERR_NO_MEM;
    }

    uint8_t *uuid_copy = (uint8_t *)shim_table_alloc(table, uuid_length);
    uint8_t *declaration = (uint8_t *)shim_table_alloc(table, (size_t)uuid_length + 1);
    uint8_t *attribute_value = (uint8_t *)shim_table_alloc(table, maximum_length);
    if (uuid_copy == NULL || declaration == NULL || attribute_value == NULL) {
        return ESP_ERR_NO_MEM;
    }
    memcpy(uuid_copy, uuid, uuid_length);
    declaration[0] = (uint8_t)(properties & 0xFF);
    memcpy(declaration + 1, uuid, uuid_length);
    if (value_length > 0) {
        memcpy(attribute_value, value, value_length);
    }

    const uint16_t characteristic_index = table->characteristic_count;
    uint16_t entry_index = table->entry_count;

    // Characteristic declaration.
    table->entries[entry_index] = (esp_gatts_attr_db_t){
        .attr_control = {.auto_rsp = ESP_GATT_AUTO_RSP},
        .att_desc = {
            .uuid_length = ESP_UUID_LEN_16,
            .uuid_p = (uint8_t *)shim_uuid_characteristic_declaration,
            .perm = ESP_GATT_PERM_READ,
            .max_length = (uint16_t)(uuid_length + 1),
            .length = (uint16_t)(uuid_length + 1),
            .value = declaration,
        },
    };
    entry_index++;

    // Characteristic value attribute. Writable characteristics respond from
    // the application so prepared writes and application callbacks can run.
    const bool writable = (properties & (ESP_GATT_CHAR_PROP_BIT_WRITE | ESP_GATT_CHAR_PROP_BIT_WRITE_NR)) != 0;
    table->entries[entry_index] = (esp_gatts_attr_db_t){
        .attr_control = {.auto_rsp = writable ? ESP_GATT_RSP_BY_APP : ESP_GATT_AUTO_RSP},
        .att_desc = {
            .uuid_length = uuid_length,
            .uuid_p = uuid_copy,
            .perm = permissions,
            .max_length = maximum_length,
            .length = value_length,
            .value = attribute_value,
        },
    };
    table->value_indices[characteristic_index] = entry_index;
    entry_index++;

    // Client characteristic configuration descriptor for notify/indicate.
    if ((properties & (ESP_GATT_CHAR_PROP_BIT_NOTIFY | ESP_GATT_CHAR_PROP_BIT_INDICATE)) != 0) {
        uint8_t *cccd_default = (uint8_t *)shim_table_alloc(table, 2);
        if (cccd_default == NULL) {
            return ESP_ERR_NO_MEM;
        }
        table->entries[entry_index] = (esp_gatts_attr_db_t){
            .attr_control = {.auto_rsp = ESP_GATT_AUTO_RSP},
            .att_desc = {
                .uuid_length = ESP_UUID_LEN_16,
                .uuid_p = (uint8_t *)shim_uuid_client_characteristic_configuration,
                .perm = ESP_GATT_PERM_READ | ESP_GATT_PERM_WRITE,
                .max_length = 2,
                .length = 2,
                .value = cccd_default,
            },
        };
        table->cccd_indices[characteristic_index] = entry_index;
        table->has_cccd[characteristic_index] = true;
        entry_index++;
    }

    table->entry_count = entry_index;
    table->characteristic_count = (uint8_t)(characteristic_index + 1);
    return ESP_OK;
}

uint16_t shim_ble_gatt_table_entry_count(const shim_ble_gatt_table_t *table) {
    return table == NULL ? 0 : table->entry_count;
}

esp_err_t shim_ble_gatt_table_register(shim_ble_gatt_table_t *table,
                                       esp_gatt_if_t gatts_if,
                                       uint8_t service_instance) {
    if (table == NULL || !table->has_service || table->entry_count == 0) {
        return ESP_ERR_INVALID_ARG;
    }
    return esp_ble_gatts_create_attr_tab(table->entries, gatts_if, table->entry_count, service_instance);
}

esp_err_t shim_ble_gatt_table_record_handles(shim_ble_gatt_table_t *table,
                                             const uint16_t *handles,
                                             uint16_t count) {
    if (table == NULL || handles == NULL || count != table->entry_count) {
        return ESP_ERR_INVALID_ARG;
    }
    table->service_handle = handles[0];
    for (uint8_t i = 0; i < table->characteristic_count; i++) {
        table->value_handles[i] = handles[table->value_indices[i]];
        table->cccd_handles[i] = table->has_cccd[i] ? handles[table->cccd_indices[i]] : 0;
    }
    return ESP_OK;
}

uint16_t shim_ble_gatt_table_service_handle(const shim_ble_gatt_table_t *table) {
    return table == NULL ? 0 : table->service_handle;
}

uint16_t shim_ble_gatt_table_value_handle(const shim_ble_gatt_table_t *table,
                                          size_t characteristic_index) {
    if (table == NULL || characteristic_index >= table->characteristic_count) {
        return 0;
    }
    return table->value_handles[characteristic_index];
}

uint16_t shim_ble_gatt_table_cccd_handle(const shim_ble_gatt_table_t *table,
                                         size_t characteristic_index) {
    if (table == NULL || characteristic_index >= table->characteristic_count) {
        return 0;
    }
    return table->cccd_handles[characteristic_index];
}

esp_err_t shim_ble_gatts_send_response(esp_gatt_if_t gatts_if,
                                       uint16_t conn_id,
                                       uint32_t trans_id,
                                       esp_gatt_status_t status) {
    return esp_ble_gatts_send_response(gatts_if, conn_id, trans_id, status, NULL);
}

esp_err_t shim_ble_gatts_send_value_response(esp_gatt_if_t gatts_if,
                                             uint16_t conn_id,
                                             uint32_t trans_id,
                                             esp_gatt_status_t status,
                                             uint16_t handle,
                                             uint16_t offset,
                                             const uint8_t *value,
                                             uint16_t length) {
    esp_gatt_rsp_t rsp;
    memset(&rsp, 0, sizeof(rsp));
    rsp.attr_value.handle = handle;
    rsp.attr_value.offset = offset;
    uint16_t copy_length = length;
    if (copy_length > ESP_GATT_MAX_ATTR_LEN) {
        copy_length = ESP_GATT_MAX_ATTR_LEN;
    }
    rsp.attr_value.len = copy_length;
    if (copy_length > 0 && value != NULL) {
        memcpy(rsp.attr_value.value, value, copy_length);
    }
    return esp_ble_gatts_send_response(gatts_if, conn_id, trans_id, status, &rsp);
}

void shim_ble_gatts_connect_address(const esp_ble_gatts_cb_param_t *param, uint8_t *out) {
    if (param == NULL || out == NULL) {
        return;
    }
    memcpy(out, param->connect.remote_bda, 6);
}

void shim_ble_gatts_disconnect_address(const esp_ble_gatts_cb_param_t *param, uint8_t *out) {
    if (param == NULL || out == NULL) {
        return;
    }
    memcpy(out, param->disconnect.remote_bda, 6);
}
