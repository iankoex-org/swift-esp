// CESPTSENS — per-component bindings for ESP-IDF's temperature sensor API.
// Import only what you need; the full surface is also in CESPIDF.

#ifndef CESP_TSENS_H
#define CESP_TSENS_H

#include "driver/temperature_sensor.h"

// Threshold interrupts are only available on targets with
// SOC_TEMPERATURE_SENSOR_INTR_SUPPORT. The shims keep the same Swift-facing
// surface on other targets and return ESP_ERR_NOT_SUPPORTED at runtime.

#if SOC_TEMPERATURE_SENSOR_INTR_SUPPORT
typedef temperature_sensor_threshold_event_data_t shim_tsens_event_t;
typedef temperature_thres_cb_t shim_tsens_callback_t;

static inline bool shim_tsens_event_below_low(const shim_tsens_event_t *event) {
    return event->intr_condition == TEMPERATURE_VAL_LOWER_THAN_LOW_THRESHOLD;
}

static inline esp_err_t shim_tsens_set_absolute_threshold(
    temperature_sensor_handle_t handle, float high, float low) {
    temperature_sensor_abs_threshold_config_t config;
    config.high_threshold = high;
    config.low_threshold = low;
    return temperature_sensor_set_absolute_threshold(handle, &config);
}

static inline esp_err_t shim_tsens_set_delta_threshold(
    temperature_sensor_handle_t handle, float increase, float decrease) {
    temperature_sensor_delta_threshold_config_t config;
    config.increase_delta = increase;
    config.decrease_delta = decrease;
    return temperature_sensor_set_delta_threshold(handle, &config);
}

static inline esp_err_t shim_tsens_register_callbacks(
    temperature_sensor_handle_t handle, shim_tsens_callback_t callback, void *user_ctx) {
    temperature_sensor_event_callbacks_t callbacks;
    callbacks.on_threshold = callback;
    return temperature_sensor_register_callbacks(handle, &callbacks, user_ctx);
}
#else
typedef struct {
    int celsius_value;
    int intr_condition;
} shim_tsens_event_t;
typedef bool (*shim_tsens_callback_t)(
    temperature_sensor_handle_t, const shim_tsens_event_t *, void *);

static inline bool shim_tsens_event_below_low(const shim_tsens_event_t *event) {
    (void)event;
    return false;
}

static inline esp_err_t shim_tsens_set_absolute_threshold(
    temperature_sensor_handle_t handle, float high, float low) {
    (void)handle;
    (void)high;
    (void)low;
    return ESP_ERR_NOT_SUPPORTED;
}

static inline esp_err_t shim_tsens_set_delta_threshold(
    temperature_sensor_handle_t handle, float increase, float decrease) {
    (void)handle;
    (void)increase;
    (void)decrease;
    return ESP_ERR_NOT_SUPPORTED;
}

static inline esp_err_t shim_tsens_register_callbacks(
    temperature_sensor_handle_t handle, shim_tsens_callback_t callback, void *user_ctx) {
    (void)handle;
    (void)callback;
    (void)user_ctx;
    return ESP_ERR_NOT_SUPPORTED;
}
#endif

#endif /* CESP_TSENS_H */
