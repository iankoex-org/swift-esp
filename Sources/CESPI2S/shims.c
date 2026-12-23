#include "CESPI2S.h"

#include "driver/gpio.h"

static i2s_data_bit_width_t shim_i2s_bit_width(int bits)
{
    switch (bits) {
    case 8:
        return I2S_DATA_BIT_WIDTH_8BIT;
    case 16:
        return I2S_DATA_BIT_WIDTH_16BIT;
    case 24:
        return I2S_DATA_BIT_WIDTH_24BIT;
    case 32:
    default:
        return I2S_DATA_BIT_WIDTH_32BIT;
    }
}

static i2s_slot_mode_t shim_i2s_slot_mode(bool stereo)
{
    return stereo ? I2S_SLOT_MODE_STEREO : I2S_SLOT_MODE_MONO;
}

static i2s_mclk_multiple_t shim_i2s_mclk_multiple(uint32_t multiple)
{
    switch (multiple) {
    case 128:
        return I2S_MCLK_MULTIPLE_128;
    case 192:
        return I2S_MCLK_MULTIPLE_192;
    case 384:
        return I2S_MCLK_MULTIPLE_384;
    case 512:
        return I2S_MCLK_MULTIPLE_512;
    case 576:
        return I2S_MCLK_MULTIPLE_576;
    case 768:
        return I2S_MCLK_MULTIPLE_768;
    case 1024:
        return I2S_MCLK_MULTIPLE_1024;
    case 1152:
        return I2S_MCLK_MULTIPLE_1152;
    case 256:
    default:
        return I2S_MCLK_MULTIPLE_256;
    }
}

static void shim_i2s_delete_handles(i2s_chan_handle_t tx, i2s_chan_handle_t rx)
{
    if (tx != NULL) {
        i2s_del_channel(tx);
    }
    if (rx != NULL) {
        i2s_del_channel(rx);
    }
}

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
    i2s_chan_handle_t *out_rx)
{
    if (out_tx == NULL || out_rx == NULL) {
        return ESP_ERR_INVALID_ARG;
    }
    i2s_chan_config_t chan_cfg = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_AUTO, I2S_ROLE_MASTER);
    i2s_chan_handle_t tx = NULL;
    i2s_chan_handle_t rx = NULL;
    esp_err_t err = i2s_new_channel(&chan_cfg, &tx, &rx);
    if (err != ESP_OK) {
        return err;
    }

    i2s_std_config_t std_cfg = {
        .clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(sample_rate_hz),
        .slot_cfg = I2S_STD_MSB_SLOT_DEFAULT_CONFIG(
            shim_i2s_bit_width(data_bit_width_bits), shim_i2s_slot_mode(stereo)),
        .gpio_cfg = {
            .mclk = (gpio_num_t)mclk_gpio,
            .bclk = (gpio_num_t)bclk_gpio,
            .ws = (gpio_num_t)ws_gpio,
            .dout = (gpio_num_t)dout_gpio,
            .din = (gpio_num_t)din_gpio,
            .invert_flags = {
                .mclk_inv = false,
                .bclk_inv = false,
                .ws_inv = false,
            },
        },
    };
    std_cfg.clk_cfg.mclk_multiple = shim_i2s_mclk_multiple(mclk_multiple);

    err = i2s_channel_init_std_mode(tx, &std_cfg);
    if (err == ESP_OK) {
        err = i2s_channel_init_std_mode(rx, &std_cfg);
    }
    if (err != ESP_OK) {
        shim_i2s_delete_handles(tx, rx);
        return err;
    }
    *out_tx = tx;
    *out_rx = rx;
    return ESP_OK;
}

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
    i2s_chan_handle_t *out_rx)
{
    if (out_tx == NULL || out_rx == NULL) {
        return ESP_ERR_INVALID_ARG;
    }
    i2s_chan_config_t chan_cfg = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_AUTO, I2S_ROLE_MASTER);
    i2s_chan_handle_t tx = NULL;
    i2s_chan_handle_t rx = NULL;
    esp_err_t err = i2s_new_channel(&chan_cfg, &tx, &rx);
    if (err != ESP_OK) {
        return err;
    }

    i2s_tdm_config_t tdm_cfg = {
        .clk_cfg = I2S_TDM_CLK_DEFAULT_CONFIG(sample_rate_hz),
        .slot_cfg = I2S_TDM_MSB_SLOT_DEFAULT_CONFIG(
            shim_i2s_bit_width(data_bit_width_bits),
            shim_i2s_slot_mode(stereo),
            slot_mask),
        .gpio_cfg = {
            .mclk = (gpio_num_t)mclk_gpio,
            .bclk = (gpio_num_t)bclk_gpio,
            .ws = (gpio_num_t)ws_gpio,
            .dout = (gpio_num_t)dout_gpio,
            .din = (gpio_num_t)din_gpio,
            .invert_flags = {
                .mclk_inv = false,
                .bclk_inv = false,
                .ws_inv = false,
            },
        },
    };
    tdm_cfg.clk_cfg.mclk_multiple = shim_i2s_mclk_multiple(mclk_multiple);

    err = i2s_channel_init_tdm_mode(tx, &tdm_cfg);
    if (err == ESP_OK) {
        err = i2s_channel_init_tdm_mode(rx, &tdm_cfg);
    }
    if (err != ESP_OK) {
        shim_i2s_delete_handles(tx, rx);
        return err;
    }
    *out_tx = tx;
    *out_rx = rx;
    return ESP_OK;
}

esp_err_t shim_i2s_new_pdm_tx(
    uint32_t sample_rate_hz,
    int clk_gpio,
    int dout_gpio,
    i2s_chan_handle_t *out_tx)
{
    if (out_tx == NULL) {
        return ESP_ERR_INVALID_ARG;
    }
    i2s_chan_config_t chan_cfg = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_AUTO, I2S_ROLE_MASTER);
    chan_cfg.auto_clear = true;
    i2s_chan_handle_t tx = NULL;
    esp_err_t err = i2s_new_channel(&chan_cfg, &tx, NULL);
    if (err != ESP_OK) {
        return err;
    }

    i2s_pdm_tx_config_t pdm_cfg = {
        .clk_cfg = I2S_PDM_TX_CLK_DEFAULT_CONFIG(sample_rate_hz),
        .slot_cfg = I2S_PDM_TX_SLOT_DEFAULT_CONFIG(
            I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO),
        .gpio_cfg = {
            .clk = (gpio_num_t)clk_gpio,
            .dout = (gpio_num_t)dout_gpio,
            .invert_flags = {
                .clk_inv = false,
            },
        },
    };

    err = i2s_channel_init_pdm_tx_mode(tx, &pdm_cfg);
    if (err != ESP_OK) {
        i2s_del_channel(tx);
        return err;
    }
    *out_tx = tx;
    return ESP_OK;
}
