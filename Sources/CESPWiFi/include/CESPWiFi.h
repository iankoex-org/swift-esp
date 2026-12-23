// CESPWiFi — bindings for ESP-IDF's Wi-Fi API.
// Wi-Fi is kept out of CESPIDF because esp_wifi.h needs wpa_supplicant headers.

#ifndef CESP_WIFI_H
#define CESP_WIFI_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "esp_wifi.h"
#include "esp_event.h"
#include "esp_netif.h"

// WIFI_INIT_CONFIG_DEFAULT() is a function-like macro the ClangImporter cannot
// expand. Expose it as an ordinary function (same pattern as the reference
// ESP32-C6 examples).
static inline wifi_init_config_t shim_wifi_init_config_default(void) {
    wifi_init_config_t config = WIFI_INIT_CONFIG_DEFAULT();
    return config;
}

// Applies a SoftAP configuration built from plain Swift values. `wifi_config_t`
// is a C union and cannot be assembled field-by-field from Swift, so this
// helper owns the union value and calls esp_wifi_set_config(WIFI_IF_AP, ...).
// Pass password_len == 0 for an open network; otherwise the passphrase must be
// 8..63 bytes. `authmode` is a wifi_auth_mode_t value. The remaining settings
// (PMF required, SAE H2E BOTH, GTK rekeying every 600 s, BSS max idle) mirror
// the upstream wifi/getting_started/softAP defaults.
static inline esp_err_t shim_wifi_set_ap_config(
    const uint8_t *ssid, uint8_t ssid_len,
    const uint8_t *password, uint8_t password_len,
    uint8_t channel, uint8_t max_connection, bool hidden,
    int authmode, bool pmf_required) {
    if (ssid == NULL || ssid_len == 0 || ssid_len > 32 || password_len > 63 ||
        (password_len > 0 && (password == NULL || password_len < 8))) {
        return ESP_ERR_INVALID_ARG;
    }
    wifi_config_t config = {0};
    memcpy(config.ap.ssid, ssid, ssid_len);
    config.ap.ssid_len = ssid_len;
    if (password_len > 0) {
        memcpy(config.ap.password, password, password_len);
    }
    config.ap.channel = channel;
    config.ap.authmode = (wifi_auth_mode_t) authmode;
    config.ap.ssid_hidden = hidden ? 1 : 0;
    config.ap.max_connection = max_connection;
    config.ap.pmf_cfg.required = pmf_required;
    config.ap.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;
    config.ap.gtk_rekey_interval = 600;
    config.ap.bss_max_idle_cfg.period = WIFI_AP_DEFAULT_MAX_IDLE_PERIOD;
    config.ap.bss_max_idle_cfg.protected_keep_alive = 1;
    return esp_wifi_set_config(WIFI_IF_AP, &config);
}

#endif /* CESP_WIFI_H */
