// CESPSockets — bindings over lwIP's BSD socket API.
//
// The headers are vendored into the Swift SDK bundle by `sdk/swift-esp bundle`
// (the `lwip` component is part of the collected include set).

#ifndef CESP_SOCKETS_H
#define CESP_SOCKETS_H

#include "lwip/sockets.h"
#include "lwip/inet.h"
#include <sys/time.h>

// htons/ntohs/htonl/ntohl are function-like macros, which the ClangImporter
// cannot see. Expose them as ordinary functions.
static inline uint16_t shim_htons(uint16_t host) {
    return htons(host);
}

static inline uint16_t shim_ntohs(uint16_t network) {
    return ntohs(network);
}

static inline uint32_t shim_htonl(uint32_t host) {
    return htonl(host);
}

static inline uint32_t shim_ntohl(uint32_t network) {
    return ntohl(network);
}

// Socket constants are #defines, invisible to the ClangImporter. lwIP's
// SOCK_* constants are enum members and import fine; these cover the rest.
static inline int shim_af_inet(void) {
    return AF_INET;
}

static inline int shim_sock_dgram(void) {
    return SOCK_DGRAM;
}

static inline int shim_sol_socket(void) {
    return SOL_SOCKET;
}

static inline int shim_so_rcvtimeo(void) {
    return SO_RCVTIMEO;
}

#endif /* CESP_SOCKETS_H */
