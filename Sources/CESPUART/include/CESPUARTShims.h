// CESPUART shims for the high-level UART API: driver setup with the 8-N-1
// default framing, byte read/write wrappers and VFS select helpers.

#ifndef CESP_UART_SHIMS_H
#define CESP_UART_SHIMS_H

#include <stddef.h>
#include <stdint.h>

#include "driver/uart.h"

// Installs the UART driver with an 8-N-1 configuration at `baud_rate` and no
// event queue. `rx_buffer_size` must be greater than the hardware FIFO
// length; `tx_buffer_size` must be 0 or greater than the FIFO length.
// Returns ESP_ERR_INVALID_ARG for invalid sizes. On configuration failure the
// driver is deleted before returning.
esp_err_t shim_uart_install(
    int port,
    uint32_t baud_rate,
    int rx_buffer_size,
    int tx_buffer_size);

// Deletes an installed UART driver.
esp_err_t shim_uart_delete(int port);

// Assigns TX/RX/RTS/CTS GPIOs; negative values keep the current pin
// (UART_PIN_NO_CHANGE semantics).
esp_err_t shim_uart_set_pins(int port, int tx_gpio, int rx_gpio, int rts_gpio, int cts_gpio);

// Writes bytes to the UART; returns the number of bytes written or -1.
int shim_uart_write(int port, const void *data, size_t length);

// Reads up to `length` bytes from the UART, waiting up to `timeout_ms`;
// returns the number of bytes read or -1.
int shim_uart_read(int port, void *data, uint32_t length, uint32_t timeout_ms);

// Opens /dev/uart/<port> and switches the UART VFS layer to the driver;
// returns the file descriptor or -1.
int shim_uart_vfs_open(int port);

// Waits until the VFS file descriptor is readable or `timeout_ms` elapses.
// Returns 1 when readable, 0 on timeout and -1 on error.
int shim_uart_vfs_wait_readable(int fd, uint32_t timeout_ms);

// Reads one byte from the VFS file descriptor.
// Returns 1 on success, 0 on EOF and -1 on error.
int shim_uart_vfs_read_byte(int fd, uint8_t *out_byte);

// Closes a VFS file descriptor.
void shim_uart_vfs_close(int fd);

#endif /* CESP_UART_SHIMS_H */
