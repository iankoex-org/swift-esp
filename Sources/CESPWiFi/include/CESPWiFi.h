// CESPWiFi — bindings for ESP-IDF's Wi-Fi API.
// Wi-Fi is kept out of CESPIDF because esp_wifi.h needs wpa_supplicant headers.

#ifndef CESP_WIFI_H
#define CESP_WIFI_H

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

#endif /* CESP_WIFI_H */
