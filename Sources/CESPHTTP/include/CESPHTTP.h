// CESPHTTP — bindings for ESP-IDF's HTTP server.
#ifndef CESP_HTTP_H
#define CESP_HTTP_H

#include "esp_http_server.h"

// HTTPD_DEFAULT_CONFIG() is a function-like macro the ClangImporter cannot
// expand. Expose it as an ordinary function.
static inline httpd_config_t shim_httpd_default_config(void) {
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();
    return config;
}

#endif
