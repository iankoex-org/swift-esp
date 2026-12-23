// Internal C shims for ESPStorage filesystem/VFS support.
//
// The installed SDK bundle does not vend the FATFS (`esp_vfs_fat.h`) or
// LittleFS (`esp_littlefs.h`) headers, so this target declares the small
// subset of ESP-IDF symbols ESPStorage calls with primitive-only signatures.
// All public Swift API lives in `ESPStorage`.
//
// `swift-esp check-headers` compiles these shims against the bundle headers,
// but because the bundle lacks `esp_vfs_fat.h` and `esp_littlefs.h` it cannot
// validate the mirrored struct ABIs (ESP-IDF v6.1.1 FATFS mount config and
// joltwallet/littlefs 1.21.1 `esp_littlefs_conf_t`). The LittleFS mirror is
// compile-time guarded against `CONFIG_LITTLEFS_SDMMC_SUPPORT`; keep both
// mirrors in sync with the pinned component/IDF versions.
//
// File/directory operations use a coarse error contract: not-found conditions
// map to ESP_ERR_NOT_FOUND, allocation failure to ESP_ERR_NO_MEM, invalid
// arguments to ESP_ERR_INVALID_ARG, and other OS failures to ESP_FAIL.

#ifndef CESP_STORAGE_H
#define CESP_STORAGE_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct shim_storage_bdl_stack *shim_storage_bdl_stack_t;
typedef struct shim_storage_fat_mount *shim_storage_fat_mount_t;

typedef struct {
    uint64_t disk_size;
    uint32_t erase_size;
    uint32_t read_size;
    uint32_t write_size;
} shim_storage_bdl_geometry_t;

typedef struct {
    uint64_t size;
    int64_t mtime;
    bool is_directory;
} shim_storage_stat_t;

typedef struct {
    char name[256];
    uint8_t is_directory;
} shim_storage_dir_entry_t;

/* SPIFFS */
esp_err_t shim_storage_spiffs_mount(const char *base_path, const char *partition_label,
                                    uint32_t max_files, bool format_if_mount_failed);
esp_err_t shim_storage_spiffs_unmount(const char *partition_label);
esp_err_t shim_storage_spiffs_info(const char *partition_label, uint64_t *out_total,
                                   uint64_t *out_used);
esp_err_t shim_storage_spiffs_check(const char *partition_label);

/* LittleFS */
esp_err_t shim_storage_littlefs_mount(const char *base_path, const char *partition_label,
                                      bool format_if_mount_failed, bool read_only);
esp_err_t shim_storage_littlefs_unmount(const char *partition_label);
esp_err_t shim_storage_littlefs_info(const char *partition_label, uint64_t *out_total,
                                     uint64_t *out_used);

/* FATFS over internal flash (wear levelling) */
esp_err_t shim_storage_fat_mount(const char *base_path, const char *partition_label,
                                 bool read_only, bool format_if_mount_failed,
                                 uint32_t max_files, shim_storage_fat_mount_t *out_handle);
esp_err_t shim_storage_fat_info(shim_storage_fat_mount_t handle, uint64_t *out_total,
                                uint64_t *out_free);
esp_err_t shim_storage_fat_unmount(shim_storage_fat_mount_t handle);

/* FATFS over a partition BDL + wear-levelling BDL stack */
esp_err_t shim_storage_bdl_stack_create(const char *partition_label,
                                        shim_storage_bdl_stack_t *out_stack);
void shim_storage_bdl_stack_geometry(shim_storage_bdl_stack_t stack,
                                     shim_storage_bdl_geometry_t *out_partition,
                                     shim_storage_bdl_geometry_t *out_wear_levelled);
esp_err_t shim_storage_bdl_fat_mount(shim_storage_bdl_stack_t stack, const char *base_path,
                                     bool format_if_mount_failed, uint32_t max_files);
esp_err_t shim_storage_bdl_fat_info(shim_storage_bdl_stack_t stack, const char *base_path,
                                    uint64_t *out_total, uint64_t *out_free);
esp_err_t shim_storage_bdl_fat_unmount(shim_storage_bdl_stack_t stack, const char *base_path);
void shim_storage_bdl_stack_release(shim_storage_bdl_stack_t stack);

/* POSIX/VFS file and directory operations */
bool shim_storage_file_exists(const char *path);
esp_err_t shim_storage_file_stat(const char *path, shim_storage_stat_t *out_stat);
esp_err_t shim_storage_file_write(const char *path, const uint8_t *bytes, uint64_t length,
                                  bool append);
esp_err_t shim_storage_file_read(const char *path, uint8_t **out_bytes, uint64_t *out_length);
esp_err_t shim_storage_file_read_line(const char *path, uint8_t **out_bytes,
                                      uint64_t *out_length);
void shim_storage_buffer_free(uint8_t *bytes);
esp_err_t shim_storage_file_sync(const char *path);
esp_err_t shim_storage_file_rename(const char *from_path, const char *to_path);
esp_err_t shim_storage_file_remove(const char *path);
esp_err_t shim_storage_directory_create(const char *path);
esp_err_t shim_storage_directory_list(const char *path,
                                      shim_storage_dir_entry_t **out_entries,
                                      uint64_t *out_count);
void shim_storage_directory_free(shim_storage_dir_entry_t *entries);
void shim_storage_format_date(int64_t mtime, char *out, uint64_t out_length);
void shim_storage_format_time(int64_t mtime, char *out, uint64_t out_length);
esp_err_t shim_storage_file_md5(const char *path, uint8_t out_digest[16]);

#ifdef __cplusplus
}
#endif

#endif /* CESP_STORAGE_H */
