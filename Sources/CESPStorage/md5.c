// Chunked MD5 file digest shim for ESPStorage (PSA Crypto, via mbedtls).

#include "CESPStorage.h"
#include "psa/crypto.h"
#include <stdio.h>
#include <string.h>

// Keep PSA hashing optional for apps that never call FileSystem.md5(of:).
#pragma weak psa_hash_setup
#pragma weak psa_hash_update
#pragma weak psa_hash_finish
#pragma weak psa_hash_abort

esp_err_t shim_storage_file_md5(const char *path, uint8_t out_digest[16]) {
    if (!path || !out_digest) {
        return ESP_ERR_INVALID_ARG;
    }
    if (!psa_hash_setup || !psa_hash_update || !psa_hash_finish || !psa_hash_abort) {
        return ESP_ERR_NOT_SUPPORTED;
    }
    FILE *file = fopen(path, "rb");
    if (!file) {
        return ESP_FAIL;
    }
    psa_hash_operation_t operation = PSA_HASH_OPERATION_INIT;
    psa_status_t status = psa_hash_setup(&operation, PSA_ALG_MD5);
    if (status != PSA_SUCCESS) {
        fclose(file);
        return ESP_FAIL;
    }
    uint8_t buffer[64];
    size_t read_count;
    do {
        read_count = fread(buffer, 1, sizeof(buffer), file);
        if (read_count > 0) {
            status = psa_hash_update(&operation, buffer, read_count);
            if (status != PSA_SUCCESS) {
                (void)psa_hash_abort(&operation);
                fclose(file);
                return ESP_FAIL;
            }
        }
    } while (read_count == sizeof(buffer));

    if (ferror(file)) {
        (void)psa_hash_abort(&operation);
        fclose(file);
        return ESP_FAIL;
    }

    size_t digest_length = 0;
    status = psa_hash_finish(&operation, out_digest, 16, &digest_length);
    fclose(file);
    if (status != PSA_SUCCESS || digest_length != 16) {
        if (status != PSA_SUCCESS) {
            (void)psa_hash_abort(&operation);
        }
        return ESP_FAIL;
    }
    return ESP_OK;
}
