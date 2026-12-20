import CESPBluetooth

/// C-compatible GATTS callback registered once with Bluedroid when the shared
/// controller is brought up. Bluedroid invokes it on its BTC task; the call is
/// forwarded to the peripheral that owns the GATT interface.
func bluetoothGATTSHandler(
    _ event: esp_gatts_cb_event_t,
    _ gattsIf: esp_gatt_if_t,
    _ param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?
) {
    BluetoothController.dispatchGATTS(event: event, gattsIf: gattsIf, param: param)
}

/// C-compatible GAP callback registered once with Bluedroid when the shared
/// controller is brought up. Bluedroid invokes it on its BTC task; the call is
/// forwarded to the active advertising session.
func bluetoothGAPHandler(
    _ event: esp_gap_ble_cb_event_t,
    _ param: UnsafeMutablePointer<esp_ble_gap_cb_param_t>?
) {
    BluetoothController.dispatchGAP(event: event, param: param)
}
