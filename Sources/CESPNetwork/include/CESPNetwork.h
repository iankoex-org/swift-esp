// CESPNetwork — internal C bindings for the high-level ESPNetwork module.
//
// Covers the ESP-IDF HTTP server header, lwIP BSD UDP sockets, FreeRTOS task
// creation (macros the ClangImporter cannot import) and soft-AP netif helpers
// (IP address lookup and DHCP captive portal option 114). All high-level
// Swift API lives in Sources/ESPNetwork; this target contains only bindings.

#ifndef CESP_NETWORK_H
#define CESP_NETWORK_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "esp_err.h"
#include "esp_http_server.h"
#include "esp_netif.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "lwip/inet.h"
#include "lwip/sockets.h"

// HTTPD_DEFAULT_CONFIG() is a function-like macro the ClangImporter cannot
// expand. Expose it as an ordinary function.
static inline httpd_config_t shim_network_httpd_default_config(void) {
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();
    return config;
}

// xTaskCreate is a macro in ESP-IDF's FreeRTOS port. Expose the plain entry
// point to the Swift module (same helper pattern as ESPCore's shims, kept
// local so ESPNetwork does not need to extend CESPShims).
static inline BaseType_t shim_network_task_create(
    TaskFunction_t entry,
    const char *name,
    uint32_t stack_depth,
    void *argument,
    UBaseType_t priority,
    TaskHandle_t *created_task) {
    return xTaskCreate(entry, name, stack_depth, argument, priority, created_task);
}

static inline void shim_network_task_delete(TaskHandle_t task) {
    vTaskDelete(task);
}

// httpd_req_t::uri is a fixed-size C array imported into Swift as a tuple;
// return it as a C string pointer instead.
static inline const char *shim_network_httpd_req_uri(const httpd_req_t *request) {
    if (request == NULL) {
        return NULL;
    }
    return request->uri;
}

// Opaque-ish peer storage for a received UDP datagram so the reply can be
// sent back to the exact source address (IPv4 or IPv6).
typedef struct shim_network_peer {
    struct sockaddr_storage storage;
    socklen_t length;
} shim_network_peer_t;

// socket(AF_INET, SOCK_DGRAM, IPPROTO_IP) — the socket option enums/macros are
// awkward to map from Swift; this is a thin wrapper only.
static inline int shim_network_udp_open(void) {
    return lwip_socket(AF_INET, SOCK_DGRAM, IPPROTO_IP);
}

// Waits up to `milliseconds` for one datagram to become readable so the Swift
// receive task can periodically check its running flag and exit on its own
// instead of being deleted from another task. Returns 1 when readable, 0 on
// timeout, or -1 on error. Avoids SO_RCVTIMEO/errno, whose TLS access is not
// available when the inline shim is compiled into Embedded Swift.
static inline int shim_network_udp_wait_readable(
    int descriptor,
    uint32_t milliseconds) {
    struct pollfd entry;
    entry.fd = descriptor;
    entry.events = POLLIN;
    entry.revents = 0;
    return lwip_poll(&entry, 1, (int)milliseconds);
}

static inline int shim_network_udp_bind(int descriptor, uint16_t port) {
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_ANY);
    return lwip_bind(descriptor, (struct sockaddr *)&address, sizeof(address));
}

// Receives one datagram, storing the sender in `peer` and formatting the
// sender address into `address_text` when provided. Call after
// shim_network_udp_wait_readable() reports readable. Returns the byte count or
// -1 on error.
static inline int shim_network_udp_receive(
    int descriptor,
    uint8_t *buffer,
    size_t capacity,
    shim_network_peer_t *peer,
    char *address_text,
    size_t address_text_capacity) {
    if (peer != NULL) {
        peer->length = sizeof(peer->storage);
    }
    struct sockaddr *source = peer != NULL ? (struct sockaddr *)&peer->storage : NULL;
    socklen_t *source_length = peer != NULL ? &peer->length : NULL;
    int received = (int)lwip_recvfrom(descriptor, buffer, capacity, 0, source, source_length);
    if (received < 0) {
        return received;
    }
    if (address_text == NULL || address_text_capacity == 0 || peer == NULL) {
        return received;
    }
    address_text[0] = '\0';
    if (peer->storage.ss_family == AF_INET) {
        const struct sockaddr_in *ipv4 = (const struct sockaddr_in *)&peer->storage;
        ip4addr_ntoa_r((const ip4_addr_t *)&ipv4->sin_addr, address_text, (int)address_text_capacity);
#if LWIP_IPV6
    } else if (peer->storage.ss_family == AF_INET6) {
        const struct sockaddr_in6 *ipv6 = (const struct sockaddr_in6 *)&peer->storage;
        ip6addr_ntoa_r((const ip6_addr_t *)&ipv6->sin6_addr, address_text, (int)address_text_capacity);
#endif
    }
    return received;
}

static inline int shim_network_udp_send(
    int descriptor,
    const uint8_t *buffer,
    size_t length,
    const shim_network_peer_t *peer) {
    if (peer == NULL) {
        return -1;
    }
    return (int)lwip_sendto(
        descriptor,
        buffer,
        length,
        0,
        (const struct sockaddr *)&peer->storage,
        peer->length);
}

static inline int shim_network_close(int descriptor) {
    return lwip_close(descriptor);
}

// Reads the IPv4 address assigned to the default soft-AP network interface
// (WIFI_AP_DEF) into four network-order octets.
static inline esp_err_t shim_network_get_softap_ipv4(uint8_t octets[4]) {
    if (octets == NULL) {
        return ESP_ERR_INVALID_ARG;
    }
    esp_netif_t *netif = esp_netif_get_handle_from_ifkey("WIFI_AP_DEF");
    if (netif == NULL) {
        return ESP_ERR_NOT_FOUND;
    }
    esp_netif_ip_info_t info;
    memset(&info, 0, sizeof(info));
    esp_err_t err = esp_netif_get_ip_info(netif, &info);
    if (err != ESP_OK) {
        return err;
    }
    // lwIP stores IPv4 addresses in network byte order (big-endian), so the
    // bytes in memory are already in dotted-quad order.
    const uint8_t *bytes = (const uint8_t *)&info.ip.addr;
    octets[0] = bytes[0];
    octets[1] = bytes[1];
    octets[2] = bytes[2];
    octets[3] = bytes[3];
    return ESP_OK;
}

// Enables DHCP option 114 (captive portal URI) on the soft-AP DHCP server,
// mirroring the upstream captive_portal example's dhcp_set_captiveportal_url():
// stop the DHCP server, set the URI to http://<octets>, then restart it.
// esp_netif keeps the URI pointer for the lifetime of the DHCP server, so the
// string lives in a static buffer here (there is a single default soft-AP).
// The DHCP server is always restarted after the stop/option sequence, even
// when the option set fails; the option error is reported before a restart
// error, so ESP_OK is returned only when both operations succeed.
static inline esp_err_t shim_network_enable_dhcp_captive_portal(const uint8_t octets[4]) {
    if (octets == NULL) {
        return ESP_ERR_INVALID_ARG;
    }
    esp_netif_t *netif = esp_netif_get_handle_from_ifkey("WIFI_AP_DEF");
    if (netif == NULL) {
        return ESP_ERR_NOT_FOUND;
    }
    static char uri[32];
    int length = snprintf(
        uri,
        sizeof(uri),
        "http://%u.%u.%u.%u",
        (unsigned)octets[0],
        (unsigned)octets[1],
        (unsigned)octets[2],
        (unsigned)octets[3]);
    if (length <= 0 || (size_t)length >= sizeof(uri)) {
        return ESP_ERR_INVALID_SIZE;
    }
    // Upstream uses ESP_ERROR_CHECK_WITHOUT_ABORT for stop/start and aborts on
    // a failed option set; here stop failures are ignored, the option is set,
    // and the DHCP server is restarted unconditionally.
    (void)esp_netif_dhcps_stop(netif);
    esp_err_t option_error = esp_netif_dhcps_option(
        netif,
        ESP_NETIF_OP_SET,
        ESP_NETIF_CAPTIVEPORTAL_URI,
        uri,
        (uint32_t)length);
    esp_err_t start_error = esp_netif_dhcps_start(netif);
    if (option_error != ESP_OK) {
        return option_error;
    }
    if (start_error != ESP_OK) {
        return start_error;
    }
    return ESP_OK;
}

#endif /* CESP_NETWORK_H */
