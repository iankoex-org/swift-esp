// C shims for ESP-IDF macros the ClangImporter cannot import (function-like
// macros with format strings etc.).
//
// ESP_LOG changed API in ESP-IDF v5.5/v6 (ESP_LOG_LEVEL_LOCAL takes an
// esp_log_config_t instead of a bare esp_log_level_t). The shim owns that
// version difference so the Swift side can stay version-agnostic.

#ifndef CESP_SHIMS_H
#define CESP_SHIMS_H

#include "esp_idf_version.h"
#include "esp_log.h"
#include "esp_err.h"
#include "esp_rom_sys.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"
#include "freertos/queue.h"
#include "esp_timer.h"
#include "esp_heap_task_info.h"
#include "esp_pm.h"
#include "esp_sleep.h"
#include "driver/uart.h"
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/time.h>

static inline void shim_esp_log_level_local(const esp_log_level_t level,
                                            const char *tag,
                                            const char *message) {
// ESP-IDF >= 5.5 has two log macro flavors selected by CONFIG_LOG_VERSION:
//   version 1 (default): ESP_LOG_LEVEL_LOCAL takes a plain esp_log_level_t
//   version 2:           it takes an esp_log_config_t built via
//                        ESP_LOG_CONFIG_INIT(level)
#if ESP_IDF_VERSION >= ESP_IDF_VERSION_VAL(5, 5, 0) && ESP_LOG_VERSION == 2
    ESP_LOG_LEVEL_LOCAL(ESP_LOG_CONFIG_INIT(level), tag, "%s", message);
#else
    ESP_LOG_LEVEL_LOCAL(level, tag, "%s", message);
#endif
}

// FreeRTOS configuration/delay macros and ESP_ERROR_CHECK are function-like
// macros, which the ClangImporter cannot see. These shims give Swift the same
// behaviour with ordinary function calls.
// Converts milliseconds to ticks in 64-bit arithmetic. The pdMS_TO_TICKS
// macro multiplies in TickType_t (32-bit on the non-SMP kernel) before
// dividing, so timeouts whose millisecond value times configTICK_RATE_HZ
// exceeds UINT32_MAX (about 42.9M ms at 100 Hz) wrap to a small wrong value.
// Results that do not fit TickType_t clamp to UINT32_MAX (portMAX_DELAY).
static inline uint32_t shim_ms_to_ticks(uint32_t milliseconds) {
    uint64_t ticks = (uint64_t)milliseconds * (uint64_t)configTICK_RATE_HZ / 1000ULL;
    return ticks > (uint64_t)UINT32_MAX ? UINT32_MAX : (uint32_t)ticks;
}

static inline uint32_t shim_ticks_to_ms(uint32_t ticks) {
    return (uint32_t)pdTICKS_TO_MS(ticks);
}

static inline void shim_delay_ms(uint32_t milliseconds) {
    vTaskDelay((TickType_t)shim_ms_to_ticks(milliseconds));
}

static inline void shim_esp_error_check(esp_err_t err) {
    ESP_ERROR_CHECK(err);
}

// xTaskCreate is a macro in ESP-IDF's FreeRTOS port (it forwards to
// xTaskCreatePinnedToCore). Expose the plain entry point to Swift.
static inline BaseType_t shim_x_task_create(TaskFunction_t entry,
                                            const char *name,
                                            uint32_t stack_depth,
                                            void *argument,
                                            UBaseType_t priority,
                                            TaskHandle_t *created_task) {
    return xTaskCreate(entry, name, stack_depth, argument, priority, created_task);
}

// Variadic C functions cannot be imported into Swift. These fixed-arity
// wrappers cover the common console/formatting cases with a "%s" message.
static inline void shim_printf(const char *message) {
    printf("%s", message);
}

static inline void shim_esp_rom_printf(const char *message) {
    esp_rom_printf("%s", message);
}

static inline int shim_snprintf_int(char *buffer, size_t size,
                                    const char *label, int value) {
    return snprintf(buffer, size, "%s%d", label, value);
}

// xSemaphoreCreateMutex/CreateBinary/Take/Give are preprocessor macros in
// semphr.h, invisible to Swift. Expose ordinary functions.
static inline SemaphoreHandle_t shim_mutex_create(void) {
    return xSemaphoreCreateMutex();
}

static inline void shim_mutex_destroy(SemaphoreHandle_t mutex) {
    vSemaphoreDelete(mutex);
}

static inline void shim_mutex_lock(SemaphoreHandle_t mutex) {
    xSemaphoreTake(mutex, portMAX_DELAY);
}

static inline void shim_mutex_unlock(SemaphoreHandle_t mutex) {
    xSemaphoreGive(mutex);
}

static inline SemaphoreHandle_t shim_signal_create(void) {
    return xSemaphoreCreateBinary();
}

static inline void shim_signal_destroy(SemaphoreHandle_t signal) {
    vSemaphoreDelete(signal);
}

static inline void shim_signal_send(SemaphoreHandle_t signal) {
    xSemaphoreGive(signal);
}

static inline BaseType_t shim_signal_wait(SemaphoreHandle_t signal, TickType_t ticks) {
    return xSemaphoreTake(signal, ticks);
}


// --- ESPCore additions: tasks, queues, timers and heap diagnostics ---

static inline UBaseType_t shim_task_priority(TaskHandle_t task) {
    return uxTaskPriorityGet(task);
}

static inline const char *shim_task_name(TaskHandle_t task) {
    return pcTaskGetName(task);
}

static inline uint32_t shim_task_stack_high_water_mark(TaskHandle_t task) {
    return (uint32_t)uxTaskGetStackHighWaterMark(task);
}

static inline TaskHandle_t shim_current_task_handle(void) {
    return xTaskGetCurrentTaskHandle();
}

static inline uintptr_t shim_task_handle_id(TaskHandle_t task) {
    return (uintptr_t)task;
}

static inline BaseType_t shim_task_no_affinity(void) {
    return tskNO_AFFINITY;
}

// Deletes the calling FreeRTOS task. A task function must never return to the
// scheduler; Swift task trampolines call this after signalling completion.
// Does not return to the caller on a running task.
static inline void shim_task_delete_current(void) {
    vTaskDelete(NULL);
}

static inline QueueHandle_t shim_queue_create(uint32_t length, uint32_t item_size) {
    return xQueueCreate(length, item_size);
}

// Timeout contract for the queue shims: timeout_ms == UINT32_MAX is the
// wait-forever sentinel (mapped to portMAX_DELAY); every other value is a
// finite millisecond timeout converted without 32-bit overflow (see
// shim_ms_to_ticks above) and clamped to at most portMAX_DELAY ticks.
static inline BaseType_t shim_queue_send(QueueHandle_t queue, const void *item,
                                         uint32_t timeout_ms) {
    TickType_t ticks = (timeout_ms == UINT32_MAX)
                           ? portMAX_DELAY
                           : (TickType_t)shim_ms_to_ticks(timeout_ms);
    return xQueueSend(queue, item, ticks);
}

static inline BaseType_t shim_queue_receive(QueueHandle_t queue, void *item,
                                            uint32_t timeout_ms) {
    TickType_t ticks = (timeout_ms == UINT32_MAX)
                           ? portMAX_DELAY
                           : (TickType_t)shim_ms_to_ticks(timeout_ms);
    return xQueueReceive(queue, item, ticks);
}

static inline void shim_queue_delete(QueueHandle_t queue) {
    vQueueDelete(queue);
}

static inline int shim_esp_timer_dump(void) {
    return (int)esp_timer_dump(stdout);
}

#if CONFIG_HEAP_TASK_TRACKING
static inline void shim_heap_print_all_task_stat_overview(void) {
    heap_caps_print_all_task_stat_overview(stdout);
}

static inline void shim_heap_print_single_task_stat_overview(TaskHandle_t task) {
    heap_caps_print_single_task_stat_overview(stdout, task);
}

static inline void shim_heap_print_all_task_stat(void) {
    heap_caps_print_all_task_stat(stdout);
}

static inline void shim_heap_print_single_task_stat(TaskHandle_t task) {
    heap_caps_print_single_task_stat(stdout, task);
}
#else
static inline void shim_heap_print_all_task_stat_overview(void) {}
static inline void shim_heap_print_single_task_stat_overview(TaskHandle_t task) {
    (void)task;
}
static inline void shim_heap_print_all_task_stat(void) {}
static inline void shim_heap_print_single_task_stat(TaskHandle_t task) {
    (void)task;
}
#endif

// --- ESPCore additions: power management dump, wall clock, console flush ---

// esp_pm_dump_locks takes a FILE* stream; Swift cannot name stdout portably
// in Embedded Swift, so expose the stdout form used by the PM examples.
static inline int shim_pm_dump_locks(void) {
    return (int)esp_pm_dump_locks(stdout);
}

// Wall-clock microseconds from gettimeofday(). With
// CONFIG_LIBC_TIME_SYSCALL_USE_RTC_HRT=y the RTC high-resolution timer keeps
// counting across deep sleep, so differences measure sleep duration.
static inline int64_t shim_wall_clock_microseconds(void) {
    struct timeval now;
    gettimeofday(&now, NULL);
    return (int64_t)now.tv_sec * 1000000 + (int64_t)now.tv_usec;
}

// Waits until the UART transmit FIFO is empty so a log line is fully sent
// before the chip enters a sleep mode that powers down the console UART.
static inline esp_err_t shim_uart_wait_tx_idle(int uart_num) {
    return uart_wait_tx_idle_polling((uart_port_t)uart_num);
}

// RTC-memory-retained cell: survives deep sleep (not power-on reset or
// power loss). Implemented in shim.c with RTC_DATA_ATTR storage; Swift
// values cannot be placed in RTC memory directly.
void shim_rtc_retained_store(int64_t value);
int64_t shim_rtc_retained_load(void);

// EXT1 wake-up support varies by SoC: targets with
// SOC_PM_SUPPORT_EXT1_WAKEUP_MODE_PER_PIN use the per-pin API, older EXT1
// targets use the single-mask API, and targets without EXT1 (for example
// ESP32-C3) reject the request with ESP_ERR_NOT_SUPPORTED.
static inline esp_err_t shim_enable_ext1_wakeup_any_high(uint64_t io_mask) {
#if defined(SOC_PM_SUPPORT_EXT1_WAKEUP) && SOC_PM_SUPPORT_EXT1_WAKEUP
#if defined(SOC_PM_SUPPORT_EXT1_WAKEUP_MODE_PER_PIN) && SOC_PM_SUPPORT_EXT1_WAKEUP_MODE_PER_PIN
    return esp_sleep_enable_ext1_wakeup_io(io_mask, ESP_EXT1_WAKEUP_ANY_HIGH);
#else
    return esp_sleep_enable_ext1_wakeup(io_mask, ESP_EXT1_WAKEUP_ANY_HIGH);
#endif
#else
    (void)io_mask;
    return ESP_ERR_NOT_SUPPORTED;
#endif
}

#endif /* CESP_SHIMS_H */
