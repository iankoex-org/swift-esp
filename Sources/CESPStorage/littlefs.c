// LittleFS VFS shims for ESPStorage.
//
// The LittleFS component comes from the managed `joltwallet/littlefs`
// dependency (pinned to 1.21.1) and its header is not part of the installed
// SDK bundle, so the configuration struct ABI is mirrored here for the default
// configuration with SDMMC support disabled. If the component is built with
// `CONFIG_LITTLEFS_SDMMC_SUPPORT` enabled the struct layout changes, so fail
// the build instead of passing a mismatched configuration.
// Note: `swift-esp check-headers` cannot validate this mirrored ABI because
// the bundle lacks `esp_littlefs.h`; the version pin and this guard are the
// compile-time checks.

#include "CESPStorage.h"
#include "esp_blockdev.h"
#include "esp_partition.h"

#if defined(CONFIG_LITTLEFS_SDMMC_SUPPORT)
#error "CESPStorage littlefs.c mirrors joltwallet/littlefs 1.21.1 esp_littlefs_conf_t only when CONFIG_LITTLEFS_SDMMC_SUPPORT is disabled; update the mirror"
#endif

typedef struct {
    const char *base_path;
    const char *partition_label;
    const esp_partition_t *partition;
    esp_blockdev_handle_t blockdev;
    uint8_t format_if_mount_failed:1;
    uint8_t read_only:1;
    uint8_t dont_mount:1;
    uint8_t grow_on_mount:1;
} shim_littlefs_conf_t;

extern esp_err_t esp_vfs_littlefs_register(const shim_littlefs_conf_t *conf);
extern esp_err_t esp_vfs_littlefs_unregister(const char *partition_label);
extern esp_err_t esp_littlefs_info(const char *partition_label, size_t *total_bytes,
                                   size_t *used_bytes);

// Keep LittleFS optional for apps that only use other filesystems.
#pragma weak esp_vfs_littlefs_register
#pragma weak esp_vfs_littlefs_unregister
#pragma weak esp_littlefs_info

esp_err_t shim_storage_littlefs_mount(const char *base_path, const char *partition_label,
                                      bool format_if_mount_failed, bool read_only) {
    if (!base_path) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_vfs_littlefs_register) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    shim_littlefs_conf_t conf = {0};
    conf.base_path = base_path;
    conf.partition_label = partition_label;
    conf.format_if_mount_failed = format_if_mount_failed ? 1 : 0;
    conf.read_only = read_only ? 1 : 0;
    conf.dont_mount = 0;
    conf.grow_on_mount = 0;
    return esp_vfs_littlefs_register(&conf);
}

esp_err_t shim_storage_littlefs_unmount(const char *partition_label) {
    if (!esp_vfs_littlefs_unregister) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    return esp_vfs_littlefs_unregister(partition_label);
}

esp_err_t shim_storage_littlefs_info(const char *partition_label, uint64_t *out_total,
                                     uint64_t *out_used) {
    if (!out_total || !out_used) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_littlefs_info) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    size_t total = 0;
    size_t used = 0;
    esp_err_t err = esp_littlefs_info(partition_label, &total, &used);
    if (err == ESP_OK) {
        *out_total = (uint64_t)total;
        *out_used = (uint64_t)used;
    }
    return err;
}
