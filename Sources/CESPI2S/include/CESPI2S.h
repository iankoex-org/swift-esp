// CESPI2S — per-component bindings for ESP-IDF's I2S driver plus shims for
// the compound-literal configuration macros that Swift cannot call directly.

#ifndef CESP_I2S_H
#define CESP_I2S_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "driver/i2s_common.h"
#include "driver/i2s_std.h"
#include "driver/i2s_pdm.h"
#include "driver/i2s_tdm.h"

// Allocates and initializes one I2S controller in standard (STD) duplex mode:
// a shared transmitter/receiver pair with BCLK and WS shared between them.
// On failure both channel handles are deleted before returning.
esp_err_t shim_i2s_new_std_duplex(
    uint32_t sample_rate_hz,
    int data_bit_width_bits,
    bool stereo,
    uint32_t mclk_multiple,
    int bclk_gpio,
    int ws_gpio,
    int dout_gpio,
    int din_gpio,
    int mclk_gpio,
    i2s_chan_handle_t *out_tx,
    i2s_chan_handle_t *out_rx);

// Allocates and initializes one I2S controller in TDM duplex mode with the
// given active-slot mask. On failure both channel handles are deleted.
esp_err_t shim_i2s_new_tdm_duplex(
    uint32_t sample_rate_hz,
    int data_bit_width_bits,
    bool stereo,
    uint32_t slot_mask,
    uint32_t mclk_multiple,
    int bclk_gpio,
    int ws_gpio,
    int dout_gpio,
    int din_gpio,
    int mclk_gpio,
    i2s_chan_handle_t *out_tx,
    i2s_chan_handle_t *out_rx);

// Allocates and initializes one I2S TX channel in PDM TX codec line mode.
// On failure the channel handle is deleted before returning.
esp_err_t shim_i2s_new_pdm_tx(
    uint32_t sample_rate_hz,
    int clk_gpio,
    int dout_gpio,
    i2s_chan_handle_t *out_tx);

#endif /* CESP_I2S_H */
