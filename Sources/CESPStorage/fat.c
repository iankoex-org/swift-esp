// FATFS-over-wear-levelling VFS shims for ESPStorage.
//
// `esp_vfs_fat.h` is not vendored in the installed SDK bundle, so the mount
// configuration struct ABI and the subset of functions used by ESPStorage are
// declared here (matching ESP-IDF v6.1.1 `components/fatfs/vfs/esp_vfs_fat.h`).
// Note: `swift-esp check-headers` only checks that these declarations compile
// against the bundle; it cannot validate the mirrored ABI because the bundle
// lacks `esp_vfs_fat.h`.
//
// A NULL `partition_label` selects the first data/fat partition, matching
// ESP-IDF `esp_vfs_fat_spiflash_mount_rw_wl` / `mount_ro`. In read-only mode
// `format_if_mount_failed` is ignored (the raw read-only mount cannot format).

#include "CESPStorage.h"
#include "wear_levelling.h"
#include <stdlib.h>
#include <string.h>

typedef struct {
    bool format_if_mount_failed;
    int max_files;
    size_t allocation_unit_size;
    bool disk_status_check_enable;
    bool use_one_fat;
} shim_fat_mount_config_t;

extern esp_err_t esp_vfs_fat_spiflash_mount_rw_wl(const char *base_path,
                                                  const char *partition_label,
                                                  const shim_fat_mount_config_t *mount_config,
                                                  wl_handle_t *wl_handle);
extern esp_err_t esp_vfs_fat_spiflash_unmount_rw_wl(const char *base_path, wl_handle_t wl_handle);
extern esp_err_t esp_vfs_fat_spiflash_mount_ro(const char *base_path,
                                               const char *partition_label,
                                               const shim_fat_mount_config_t *mount_config);
extern esp_err_t esp_vfs_fat_spiflash_unmount_ro(const char *base_path,
                                                 const char *partition_label);
extern esp_err_t esp_vfs_fat_info(const char *base_path, uint64_t *out_total_bytes,
                                  uint64_t *out_free_bytes);

// Keep FatFS optional for apps that only use other filesystems.
#pragma weak esp_vfs_fat_spiflash_mount_rw_wl
#pragma weak esp_vfs_fat_spiflash_unmount_rw_wl
#pragma weak esp_vfs_fat_spiflash_mount_ro
#pragma weak esp_vfs_fat_spiflash_unmount_ro
#pragma weak esp_vfs_fat_info

#ifndef CONFIG_WL_SECTOR_SIZE
#define CONFIG_WL_SECTOR_SIZE 4096
#endif

struct shim_storage_fat_mount {
    char *base_path;
    char *partition_label;
    bool read_only;
    wl_handle_t wl_handle;
};

static char *shim_storage_strdup(const char *value) {
    size_t length = strlen(value) + 1;
    char *copy = (char *)malloc(length);
    if (!copy) {
        return NULL;
    }
    memcpy(copy, value, length);
    return copy;
}

esp_err_t shim_storage_fat_mount(const char *base_path, const char *partition_label,
                                 bool read_only, bool format_if_mount_failed,
                                 uint32_t max_files, shim_storage_fat_mount_t *out_handle) {
    if (!base_path || !out_handle) {
        return ESP_ERR_INVALID_ARG;
    }
    *out_handle = NULL;
    if (read_only) {
        if (!esp_vfs_fat_spiflash_mount_ro) {
            return ESP_ERR_NOT_SUPPORTED;
        }
    } else if (!esp_vfs_fat_spiflash_mount_rw_wl) {
        return ESP_ERR_NOT_SUPPORTED;
    }

    struct shim_storage_fat_mount *handle =
        (struct shim_storage_fat_mount *)malloc(sizeof(*handle));
    if (!handle) {
        return ESP_ERR_NO_MEM;
    }
    handle->base_path = shim_storage_strdup(base_path);
    handle->partition_label =
        partition_label ? shim_storage_strdup(partition_label) : NULL;
    if (!handle->base_path || (partition_label && !handle->partition_label)) {
        free(handle->base_path);
        free(handle->partition_label);
        free(handle);
        return ESP_ERR_NO_MEM;
    }
    handle->read_only = read_only;
    handle->wl_handle = WL_INVALID_HANDLE;

    shim_fat_mount_config_t config = {0};
    config.format_if_mount_failed = read_only ? false : format_if_mount_failed;
    config.max_files = (int)max_files;
    config.allocation_unit_size = CONFIG_WL_SECTOR_SIZE;
    config.disk_status_check_enable = false;
    config.use_one_fat = false;

    esp_err_t err;
    if (read_only) {
        err = esp_vfs_fat_spiflash_mount_ro(base_path, partition_label, &config);
    } else {
        err = esp_vfs_fat_spiflash_mount_rw_wl(base_path, partition_label, &config,
                                               &handle->wl_handle);
    }
    if (err != ESP_OK) {
        free(handle->base_path);
        free(handle->partition_label);
        free(handle);
        return err;
    }
    *out_handle = handle;
    return ESP_OK;
}

esp_err_t shim_storage_fat_info(shim_storage_fat_mount_t handle, uint64_t *out_total,
                                uint64_t *out_free) {
    if (!handle || !out_total || !out_free) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_vfs_fat_info) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    return esp_vfs_fat_info(handle->base_path, out_total, out_free);
}

esp_err_t shim_storage_fat_unmount(shim_storage_fat_mount_t handle) {
    if (!handle) {
        return ESP_ERR_INVALID_ARG;
    }
    esp_err_t err;
    if (handle->read_only) {
        if (!esp_vfs_fat_spiflash_unmount_ro) {
            return ESP_ERR_NOT_SUPPORTED;
        }
        err = esp_vfs_fat_spiflash_unmount_ro(handle->base_path, handle->partition_label);
    } else {
        if (!esp_vfs_fat_spiflash_unmount_rw_wl) {
            return ESP_ERR_NOT_SUPPORTED;
        }
        err = esp_vfs_fat_spiflash_unmount_rw_wl(handle->base_path, handle->wl_handle);
    }
    if (err == ESP_OK || err == ESP_ERR_INVALID_STATE) {
        // Free the wrapper once the VFS mount is gone: either the unmount
        // succeeded, or the mount was already unregistered (invalid state).
        // On other errors keep the handle so a retry / deinit can unmount it.
        free(handle->base_path);
        free(handle->partition_label);
        free(handle);
    }
    return err;
}
