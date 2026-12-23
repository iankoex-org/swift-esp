// SPIFFS VFS shims for ESPStorage.

#include "CESPStorage.h"
#include "esp_spiffs.h"

// Keep the SPIFFS component optional for apps that only use other filesystems.
#pragma weak esp_vfs_spiffs_register
#pragma weak esp_vfs_spiffs_unregister
#pragma weak esp_spiffs_info
#pragma weak esp_spiffs_check

esp_err_t shim_storage_spiffs_mount(const char *base_path, const char *partition_label,
                                    uint32_t max_files, bool format_if_mount_failed) {
    if (!base_path) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_vfs_spiffs_register) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    esp_vfs_spiffs_conf_t conf = {0};
    conf.base_path = base_path;
    conf.partition_label = partition_label;
    conf.max_files = (size_t)max_files;
    conf.format_if_mount_failed = format_if_mount_failed;
    return esp_vfs_spiffs_register(&conf);
}

esp_err_t shim_storage_spiffs_unmount(const char *partition_label) {
    if (!esp_vfs_spiffs_unregister) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    return esp_vfs_spiffs_unregister(partition_label);
}

esp_err_t shim_storage_spiffs_info(const char *partition_label, uint64_t *out_total,
                                   uint64_t *out_used) {
    if (!out_total || !out_used) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_spiffs_info) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    size_t total = 0;
    size_t used = 0;
    esp_err_t err = esp_spiffs_info(partition_label, &total, &used);
    if (err == ESP_OK) {
        *out_total = (uint64_t)total;
        *out_used = (uint64_t)used;
    }
    return err;
}

esp_err_t shim_storage_spiffs_check(const char *partition_label) {
    if (!esp_spiffs_check) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    return esp_spiffs_check(partition_label);
}
