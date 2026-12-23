// CESPLEDC — per-component bindings for ESP-IDF's LEDC API.
// Import only what you need; the full surface is also in CESPIDF.

#ifndef CESP_LEDC_H
#define CESP_LEDC_H

#include <stdbool.h>
#include <stdint.h>

#include "driver/ledc.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

// Binary semaphore helpers for the LEDC fade-end ISR callback. The callback
// gives the semaphore from ISR context; a task waits on it.
static inline SemaphoreHandle_t shim_ledc_fade_semaphore_create(void) {
    return xSemaphoreCreateBinary();
}

static inline void shim_ledc_fade_semaphore_delete(SemaphoreHandle_t semaphore) {
    if (semaphore != NULL) {
        vSemaphoreDelete(semaphore);
    }
}

static inline bool shim_ledc_fade_semaphore_give_from_isr(SemaphoreHandle_t semaphore) {
    BaseType_t woken = pdFALSE;
    xSemaphoreGiveFromISR(semaphore, &woken);
    return woken == pdTRUE;
}

// Task-context give, used by `stop()` to wake a task blocked in
// `waitForFade` so it can re-check the stopped state.
static inline bool shim_ledc_fade_semaphore_give(SemaphoreHandle_t semaphore) {
    return xSemaphoreGive(semaphore) == pdTRUE;
}

static inline bool shim_ledc_fade_semaphore_take(SemaphoreHandle_t semaphore, uint32_t ticks) {
    return xSemaphoreTake(semaphore, (TickType_t)ticks) == pdTRUE;
}

#endif /* CESP_LEDC_H */
