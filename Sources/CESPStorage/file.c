// VFS-facing file and directory shims for ESPStorage.

#include "CESPStorage.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

// Coarse errno mapping shared by the file operations: not-found, allocation
// and invalid-argument conditions get dedicated codes; everything else maps
// to ESP_FAIL. The Swift API documents this contract.
static esp_err_t shim_storage_errno_error(void) {
    switch (errno) {
        case ENOENT:
        case ENOTDIR:
            return ESP_ERR_NOT_FOUND;
        case ENOMEM:
            return ESP_ERR_NO_MEM;
        case EINVAL:
        case ENAMETOOLONG:
            return ESP_ERR_INVALID_ARG;
        default:
            return ESP_FAIL;
    }
}

bool shim_storage_file_exists(const char *path) {
    struct stat info;
    return path && stat(path, &info) == 0;
}

esp_err_t shim_storage_file_stat(const char *path, shim_storage_stat_t *out_stat) {
    if (!path || !out_stat) {
        return ESP_ERR_INVALID_ARG;
    }
    struct stat info;
    if (stat(path, &info) != 0) {
        return shim_storage_errno_error();
    }
    out_stat->size = (uint64_t)info.st_size;
    out_stat->mtime = (int64_t)info.st_mtime;
    out_stat->is_directory = S_ISDIR(info.st_mode) ? true : false;
    return ESP_OK;
}

esp_err_t shim_storage_file_write(const char *path, const uint8_t *bytes, uint64_t length,
                                  bool append) {
    if (!path || (!bytes && length > 0)) {
        return ESP_ERR_INVALID_ARG;
    }
    if (length > (uint64_t)SIZE_MAX) {
        return ESP_ERR_INVALID_SIZE;
    }
    FILE *file = fopen(path, append ? "ab" : "wb");
    if (!file) {
        return shim_storage_errno_error();
    }
    size_t count = (size_t)length;
    size_t written = count ? fwrite(bytes, 1, count, file) : 0;
    int write_error = ferror(file);
    int close_code = fclose(file);
    if (written != count || write_error || close_code != 0) {
        return ESP_FAIL;
    }
    return ESP_OK;
}

esp_err_t shim_storage_file_read(const char *path, uint8_t **out_bytes, uint64_t *out_length) {
    if (!path || !out_bytes || !out_length) {
        return ESP_ERR_INVALID_ARG;
    }
    *out_bytes = NULL;
    *out_length = 0;
    FILE *file = fopen(path, "rb");
    if (!file) {
        return shim_storage_errno_error();
    }
    if (fseek(file, 0, SEEK_END) != 0) {
        fclose(file);
        return ESP_FAIL;
    }
    long size = ftell(file);
    if (size < 0 || fseek(file, 0, SEEK_SET) != 0) {
        fclose(file);
        return ESP_FAIL;
    }
    uint8_t *buffer = NULL;
    if (size > 0) {
        buffer = (uint8_t *)malloc((size_t)size);
        if (!buffer) {
            fclose(file);
            return ESP_ERR_NO_MEM;
        }
        if (fread(buffer, 1, (size_t)size, file) != (size_t)size) {
            free(buffer);
            fclose(file);
            return ESP_FAIL;
        }
    }
    fclose(file);
    *out_bytes = buffer;
    *out_length = (uint64_t)size;
    return ESP_OK;
}

esp_err_t shim_storage_file_read_line(const char *path, uint8_t **out_bytes,
                                      uint64_t *out_length) {
    if (!path || !out_bytes || !out_length) {
        return ESP_ERR_INVALID_ARG;
    }
    *out_bytes = NULL;
    *out_length = 0;
    FILE *file = fopen(path, "rb");
    if (!file) {
        return shim_storage_errno_error();
    }
    // Stream the first line into a growable buffer, stopping at CR/LF or EOF.
    // Only the line is allocated (never the whole file).
    uint8_t *buffer = NULL;
    size_t length = 0;
    size_t capacity = 0;
    uint8_t chunk[64];
    bool done = false;
    while (!done) {
        size_t count = fread(chunk, 1, sizeof(chunk), file);
        if (count == 0) {
            if (ferror(file)) {
                free(buffer);
                fclose(file);
                return ESP_FAIL;
            }
            break;
        }
        for (size_t index = 0; index < count; index++) {
            uint8_t byte = chunk[index];
            if (byte == '\n' || byte == '\r') {
                done = true;
                break;
            }
            if (length == capacity) {
                size_t next_capacity = capacity == 0 ? 64 : capacity * 2;
                uint8_t *grown = (uint8_t *)realloc(buffer, next_capacity);
                if (!grown) {
                    free(buffer);
                    fclose(file);
                    return ESP_ERR_NO_MEM;
                }
                buffer = grown;
                capacity = next_capacity;
            }
            buffer[length++] = byte;
        }
    }
    fclose(file);
    *out_bytes = buffer;
    *out_length = (uint64_t)length;
    return ESP_OK;
}

void shim_storage_buffer_free(uint8_t *bytes) {
    free(bytes);
}

esp_err_t shim_storage_file_sync(const char *path) {
    if (!path) {
        return ESP_ERR_INVALID_ARG;
    }
    int fd = open(path, O_RDWR);
    if (fd < 0) {
        return shim_storage_errno_error();
    }
    int sync_code = fsync(fd);
    int close_code = close(fd);
    return (sync_code == 0 && close_code == 0) ? ESP_OK : ESP_FAIL;
}

esp_err_t shim_storage_file_rename(const char *from_path, const char *to_path) {
    if (!from_path || !to_path) {
        return ESP_ERR_INVALID_ARG;
    }
    return rename(from_path, to_path) == 0 ? ESP_OK : shim_storage_errno_error();
}

esp_err_t shim_storage_file_remove(const char *path) {
    if (!path) {
        return ESP_ERR_INVALID_ARG;
    }
    return remove(path) == 0 ? ESP_OK : shim_storage_errno_error();
}

esp_err_t shim_storage_directory_create(const char *path) {
    if (!path) {
        return ESP_ERR_INVALID_ARG;
    }
    return mkdir(path, 0777) == 0 ? ESP_OK : shim_storage_errno_error();
}

esp_err_t shim_storage_directory_list(const char *path,
                                      shim_storage_dir_entry_t **out_entries,
                                      uint64_t *out_count) {
    if (!path || !out_entries || !out_count) {
        return ESP_ERR_INVALID_ARG;
    }
    *out_entries = NULL;
    *out_count = 0;
    DIR *dir = opendir(path);
    if (!dir) {
        return shim_storage_errno_error();
    }
    shim_storage_dir_entry_t *entries = NULL;
    size_t count = 0;
    size_t capacity = 0;
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (count == capacity) {
            size_t next_capacity = capacity == 0 ? 8 : capacity * 2;
            shim_storage_dir_entry_t *grown =
                (shim_storage_dir_entry_t *)realloc(entries, next_capacity * sizeof(*entries));
            if (!grown) {
                free(entries);
                closedir(dir);
                return ESP_ERR_NO_MEM;
            }
            entries = grown;
            capacity = next_capacity;
        }
        const char *name = entry->d_name;
        size_t name_length = strlen(name);
        size_t max_length = sizeof(entries[count].name) - 1;
        if (name_length > max_length) {
            name_length = max_length;
        }
        memcpy(entries[count].name, name, name_length);
        entries[count].name[name_length] = '\0';
        entries[count].is_directory = (entry->d_type == DT_DIR) ? 1 : 0;
        count++;
    }
    closedir(dir);
    *out_entries = entries;
    *out_count = (uint64_t)count;
    return ESP_OK;
}

void shim_storage_directory_free(shim_storage_dir_entry_t *entries) {
    free(entries);
}

void shim_storage_format_date(int64_t mtime, char *out, uint64_t out_length) {
    if (!out || out_length == 0) {
        return;
    }
    out[0] = '\0';
    time_t value = (time_t)mtime;
    struct tm timeinfo;
    if (!localtime_r(&value, &timeinfo)) {
        return;
    }
    (void)strftime(out, (size_t)out_length, "%Y-%m-%d", &timeinfo);
}

void shim_storage_format_time(int64_t mtime, char *out, uint64_t out_length) {
    if (!out || out_length == 0) {
        return;
    }
    out[0] = '\0';
    time_t value = (time_t)mtime;
    char *text = ctime(&value);
    if (!text) {
        return;
    }
    size_t index = 0;
    while (text[index] != '\0' && text[index] != '\n' &&
           (uint64_t)(index + 1) < out_length) {
        out[index] = text[index];
        index++;
    }
    out[index] = '\0';
}
