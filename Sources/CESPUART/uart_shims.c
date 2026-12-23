#include "CESPUARTShims.h"

#include <fcntl.h>
#include <stdio.h>
#include <sys/select.h>
#include <sys/time.h>
#include <unistd.h>

#include "driver/uart_vfs.h"
#include "freertos/FreeRTOS.h"

// Converts milliseconds to FreeRTOS ticks with a 64-bit intermediate so long
// timeouts do not overflow the 32-bit TickType_t multiplication, clamping to
// UINT32_MAX (portMAX_DELAY) instead.
static uint32_t uart_ms_to_ticks(uint32_t milliseconds)
{
    uint64_t ticks = (uint64_t)milliseconds * (uint64_t)configTICK_RATE_HZ / 1000ULL;
    return ticks > (uint64_t)UINT32_MAX ? UINT32_MAX : (uint32_t)ticks;
}

esp_err_t shim_uart_install(
    int port,
    uint32_t baud_rate,
    int rx_buffer_size,
    int tx_buffer_size)
{
    if (port < 0 || rx_buffer_size <= UART_HW_FIFO_LEN(port) || tx_buffer_size < 0 ||
        (tx_buffer_size > 0 && tx_buffer_size <= UART_HW_FIFO_LEN(port))) {
        return ESP_ERR_INVALID_ARG;
    }
    const uart_config_t config = {
        .baud_rate = (int)baud_rate,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };
    esp_err_t err = uart_driver_install(
        (uart_port_t)port, rx_buffer_size, tx_buffer_size, 0, NULL, 0);
    if (err != ESP_OK) {
        return err;
    }
    err = uart_param_config((uart_port_t)port, &config);
    if (err != ESP_OK) {
        uart_driver_delete((uart_port_t)port);
        return err;
    }
    return ESP_OK;
}

esp_err_t shim_uart_delete(int port)
{
    return uart_driver_delete((uart_port_t)port);
}

esp_err_t shim_uart_set_pins(int port, int tx_gpio, int rx_gpio, int rts_gpio, int cts_gpio)
{
    return uart_set_pin((uart_port_t)port, tx_gpio, rx_gpio, rts_gpio, cts_gpio);
}

int shim_uart_write(int port, const void *data, size_t length)
{
    return uart_write_bytes((uart_port_t)port, data, length);
}

int shim_uart_read(int port, void *data, uint32_t length, uint32_t timeout_ms)
{
    return uart_read_bytes((uart_port_t)port, data, length, uart_ms_to_ticks(timeout_ms));
}

int shim_uart_vfs_open(int port)
{
    char path[24];
    int written = snprintf(path, sizeof(path), "/dev/uart/%d", port);
    if (written < 0 || (size_t)written >= sizeof(path)) {
        return -1;
    }
    int fd = open(path, O_RDWR);
    if (fd >= 0) {
        uart_vfs_dev_use_driver(port);
    }
    return fd;
}

int shim_uart_vfs_wait_readable(int fd, uint32_t timeout_ms)
{
    fd_set read_fds;
    FD_ZERO(&read_fds);
    FD_SET(fd, &read_fds);
    struct timeval timeout = {
        .tv_sec = (time_t)(timeout_ms / 1000U),
        .tv_usec = (suseconds_t)((timeout_ms % 1000U) * 1000U),
    };
    int result = select(fd + 1, &read_fds, NULL, NULL, &timeout);
    if (result < 0) {
        return -1;
    }
    if (result == 0) {
        return 0;
    }
    return FD_ISSET(fd, &read_fds) ? 1 : 0;
}

int shim_uart_vfs_read_byte(int fd, uint8_t *out_byte)
{
    ssize_t result = read(fd, out_byte, 1);
    if (result < 0) {
        return -1;
    }
    return result == 0 ? 0 : 1;
}

void shim_uart_vfs_close(int fd)
{
    close(fd);
}
