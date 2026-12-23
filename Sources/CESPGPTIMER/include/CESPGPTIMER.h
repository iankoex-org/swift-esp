// CESPGPTIMER — per-component bindings for ESP-IDF's general-purpose timer
// (gptimer) API plus small shims for queue/task macros.

#ifndef CESP_GPTIMER_H
#define CESP_GPTIMER_H

#include <stdbool.h>
#include <stdint.h>

#include "driver/gptimer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"

// Alarm event copied out of an ISR and delivered to the SDK dispatch task.
typedef struct {
    uint64_t count_value;
    uint64_t alarm_value;
} shim_gptimer_alarm_event_t;

static inline QueueHandle_t shim_gptimer_queue_create(UBaseType_t length) {
    return xQueueCreate(length, sizeof(shim_gptimer_alarm_event_t));
}

static inline void shim_gptimer_queue_delete(QueueHandle_t queue) {
    if (queue != NULL) {
        vQueueDelete(queue);
    }
}

// ISR-safe send; returns true when a higher-priority task was woken.
static inline bool shim_gptimer_queue_send_from_isr(
    QueueHandle_t queue, const shim_gptimer_alarm_event_t *event) {
    BaseType_t woken = pdFALSE;
    xQueueSendFromISR(queue, event, &woken);
    return woken == pdTRUE;
}

static inline bool shim_gptimer_queue_receive(
    QueueHandle_t queue, shim_gptimer_alarm_event_t *event, uint32_t ticks) {
    return xQueueReceive(queue, event, (TickType_t)ticks) == pdTRUE;
}

#endif /* CESP_GPTIMER_H */
