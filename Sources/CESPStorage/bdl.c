// Block Device Layer (partition BDL -> wear-levelling BDL -> FatFS) shims.

#include "CESPStorage.h"
#include "esp_blockdev.h"
#include "esp_partition.h"
#include "wear_levelling.h"
#include <stdlib.h>

typedef struct {
    bool format_if_mount_failed;
    int max_files;
    size_t allocation_unit_size;
    bool disk_status_check_enable;
    bool use_one_fat;
} shim_fat_mount_config_t;

extern esp_err_t esp_vfs_fat_bdl_mount(const char *base_path, esp_blockdev_handle_t bdl_handle,
                                       const shim_fat_mount_config_t *mount_config);
extern esp_err_t esp_vfs_fat_bdl_unmount(const char *base_path, esp_blockdev_handle_t bdl_handle);
extern esp_err_t esp_vfs_fat_info(const char *base_path, uint64_t *out_total_bytes,
                                  uint64_t *out_free_bytes);

// Keep the BDL/FatFS stack optional for apps that only use other filesystems.
#pragma weak esp_partition_get_blockdev
#pragma weak wl_get_blockdev
#pragma weak esp_vfs_fat_bdl_mount
#pragma weak esp_vfs_fat_bdl_unmount
#pragma weak esp_vfs_fat_info

#ifndef CONFIG_WL_SECTOR_SIZE
#define CONFIG_WL_SECTOR_SIZE 4096
#endif

struct shim_storage_bdl_stack {
    esp_blockdev_handle_t partition;
    esp_blockdev_handle_t wear_levelled;
    shim_storage_bdl_geometry_t partition_geometry;
    shim_storage_bdl_geometry_t wear_levelled_geometry;
};

static void shim_storage_release_device(esp_blockdev_handle_t device) {
    if (device && device->ops && device->ops->release) {
        (void)device->ops->release(device);
    }
}

static shim_storage_bdl_geometry_t shim_storage_copy_geometry(const esp_blockdev_handle_t device) {
    shim_storage_bdl_geometry_t geometry = {0};
    if (device) {
        geometry.disk_size = device->geometry.disk_size;
        geometry.erase_size = (uint32_t)device->geometry.erase_size;
        geometry.read_size = (uint32_t)device->geometry.read_size;
        geometry.write_size = (uint32_t)device->geometry.write_size;
    }
    return geometry;
}

esp_err_t shim_storage_bdl_stack_create(const char *partition_label,
                                        shim_storage_bdl_stack_t *out_stack) {
    if (!partition_label || !out_stack) {
        return ESP_ERR_INVALID_ARG;
    }
    *out_stack = NULL;
    if (!esp_partition_get_blockdev || !wl_get_blockdev) {
        return ESP_ERR_NOT_SUPPORTED;
    }

    esp_blockdev_handle_t partition = NULL;
    esp_err_t err = esp_partition_get_blockdev(ESP_PARTITION_TYPE_DATA,
                                               ESP_PARTITION_SUBTYPE_DATA_FAT,
                                               partition_label, &partition);
    if (err != ESP_OK) {
        return err;
    }
    if (!partition) {
        return ESP_ERR_INVALID_STATE;
    }

    esp_blockdev_handle_t wear_levelled = NULL;
    err = wl_get_blockdev(partition, &wear_levelled);
    if (err != ESP_OK || !wear_levelled) {
        shim_storage_release_device(partition);
        return err != ESP_OK ? err : ESP_FAIL;
    }

    struct shim_storage_bdl_stack *stack =
        (struct shim_storage_bdl_stack *)malloc(sizeof(*stack));
    if (!stack) {
        shim_storage_release_device(wear_levelled);
        shim_storage_release_device(partition);
        return ESP_ERR_NO_MEM;
    }
    stack->partition = partition;
    stack->wear_levelled = wear_levelled;
    stack->partition_geometry = shim_storage_copy_geometry(partition);
    stack->wear_levelled_geometry = shim_storage_copy_geometry(wear_levelled);
    *out_stack = stack;
    return ESP_OK;
}

void shim_storage_bdl_stack_geometry(shim_storage_bdl_stack_t stack,
                                     shim_storage_bdl_geometry_t *out_partition,
                                     shim_storage_bdl_geometry_t *out_wear_levelled) {
    if (!stack) {
        return;
    }
    if (out_partition) {
        *out_partition = stack->partition_geometry;
    }
    if (out_wear_levelled) {
        *out_wear_levelled = stack->wear_levelled_geometry;
    }
}

esp_err_t shim_storage_bdl_fat_mount(shim_storage_bdl_stack_t stack, const char *base_path,
                                     bool format_if_mount_failed, uint32_t max_files) {
    if (!stack || !base_path) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_vfs_fat_bdl_mount) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    shim_fat_mount_config_t config = {0};
    config.format_if_mount_failed = format_if_mount_failed;
    config.max_files = (int)max_files;
    config.allocation_unit_size = CONFIG_WL_SECTOR_SIZE;
    config.disk_status_check_enable = false;
    config.use_one_fat = false;
    return esp_vfs_fat_bdl_mount(base_path, stack->wear_levelled, &config);
}

esp_err_t shim_storage_bdl_fat_info(shim_storage_bdl_stack_t stack, const char *base_path,
                                    uint64_t *out_total, uint64_t *out_free) {
    if (!stack || !base_path || !out_total || !out_free) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_vfs_fat_info) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    return esp_vfs_fat_info(base_path, out_total, out_free);
}

esp_err_t shim_storage_bdl_fat_unmount(shim_storage_bdl_stack_t stack, const char *base_path) {
    if (!stack || !base_path) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!esp_vfs_fat_bdl_unmount) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    return esp_vfs_fat_bdl_unmount(base_path, stack->wear_levelled);
}

void shim_storage_bdl_stack_release(shim_storage_bdl_stack_t stack) {
    if (!stack) {
        return;
    }
    shim_storage_release_device(stack->wear_levelled);
    shim_storage_release_device(stack->partition);
    free(stack);
}
