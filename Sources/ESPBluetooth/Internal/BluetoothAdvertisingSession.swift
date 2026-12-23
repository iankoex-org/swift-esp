import CESPBluetooth
import ESPCore

/// Drives one Bluedroid legacy advertising sequence (advertising data, scan
/// response, start advertising) and routes GAP completion events.
///
/// An instance is registered with ``BluetoothController`` while active; the
/// registry stores an unretained pointer, and the owning object keeps the
/// session alive until `stop()` clears the registration.
final class BluetoothAdvertisingSession: @unchecked Sendable {
    private let advertisement: BluetoothAdvertisement
    private let serviceUUIDBytes: [UInt8]
    private let mutex = ESP.Mutex()
    private let signal = ESP.Signal()

    private var registered = false
    private var stopped = false
    private var waitingForStart = false
    private var advertisingActive = false
    private var pendingSuccess = false
    private var pendingErrorCode: Int32 = 0

    init(advertisement: BluetoothAdvertisement) {
        self.advertisement = advertisement
        self.serviceUUIDBytes = advertisement.serviceUUIDs.first?.wireBaseUUIDBytes ?? []
    }

    /// Whether a scan response payload (structured or raw) will be configured.
    private var hasScanResponse: Bool {
        advertisement.rawScanResponseData != nil || !serviceUUIDBytes.isEmpty
    }

    /// Validates the advertisement payload limits.
    ///
    /// - Throws: `EspError.invalidArg` when the name is empty or too long, or
    ///   when more than one service UUID is requested.
    static func validate(_ advertisement: BluetoothAdvertisement) throws(EspError) {
        let logger = Logger(label: "ESPBluetooth")
        let nameLength = advertisement.name.utf8.count
        let maximumNameLength = advertisement.includesTransmitPower ? 23 : 26
        guard nameLength >= 1 && nameLength <= maximumNameLength else {
            logger.error("Invalid Bluetooth name length \(nameLength) (expected 1...\(maximumNameLength))")
            throw EspError.invalidArg
        }
        guard advertisement.serviceUUIDs.count <= 1 else {
            logger.error("BluetoothAdvertisement supports at most one service UUID")
            throw EspError.invalidArg
        }
        if let rawAdvertisingData = advertisement.rawAdvertisingData {
            guard rawAdvertisingData.count >= 1 && rawAdvertisingData.count <= 31 else {
                logger.error(
                    "Invalid raw advertising data length \(rawAdvertisingData.count) (expected 1...31)"
                )
                throw EspError.invalidArg
            }
            guard advertisement.serviceUUIDs.isEmpty && !advertisement.includesTransmitPower else {
                logger.error(
                    "Raw advertising data cannot be combined with structured service UUIDs or transmit power"
                )
                throw EspError.invalidArg
            }
        }
        if let rawScanResponseData = advertisement.rawScanResponseData {
            guard rawScanResponseData.count >= 1 && rawScanResponseData.count <= 31 else {
                logger.error(
                    "Invalid raw scan response length \(rawScanResponseData.count) (expected 1...31)"
                )
                throw EspError.invalidArg
            }
            guard advertisement.serviceUUIDs.isEmpty else {
                logger.error(
                    "Raw scan response data cannot be combined with structured service UUIDs"
                )
                throw EspError.invalidArg
            }
        }
        guard advertisement.mode != .nonConnectable
            || (advertisement.rawScanResponseData == nil && advertisement.serviceUUIDs.isEmpty)
        else {
            logger.error("A non-connectable, non-scannable advertisement cannot carry a scan response")
            throw EspError.invalidArg
        }
    }

    /// Starts advertising and waits until Bluedroid confirms the start.
    ///
    /// - Throws: `EspError.invalidState` when another advertisement is active
    ///   or the session was stopped; `EspError.timeout` if Bluedroid does not
    ///   report completion within 5 seconds; `EspError` from Bluedroid when
    ///   configuring the payload or starting advertising fails.
    func start() throws(EspError) {
        try BluetoothAdvertisingSession.validate(advertisement)
        let logger = Logger(label: "ESPBluetooth")

        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        waitingForStart = true
        pendingSuccess = false
        pendingErrorCode = 0
        mutex.unlock()

        try BluetoothController.registerAdvertisingSession(
            pointer: Unmanaged.passUnretained(self).toOpaque()
        )
        mutex.lock()
        let cancelledAfterRegister = stopped
        if !cancelledAfterRegister {
            registered = true
        }
        mutex.unlock()
        if cancelledAfterRegister {
            BluetoothController.unregisterAdvertisingSession(
                pointer: Unmanaged.passUnretained(self).toOpaque()
            )
            throw EspError.invalidState
        }

        mutex.lock()
        let cancelledBeforeConfiguration = stopped
        mutex.unlock()
        if cancelledBeforeConfiguration {
            unregisterIfNeeded()
            throw EspError.invalidState
        }

        do {
            try BluetoothController.setDeviceName(advertisement.name)
        } catch {
            failAndUnregister(errorCode: error.code)
            mutex.lock()
            waitingForStart = false
            mutex.unlock()
            throw error
        }

        let configureResult = configurePrimaryAdvertising()
        guard configureResult == EspError.ok.code else {
            logger.error("Failed to configure advertising data (error \(configureResult))")
            failAndUnregister(errorCode: configureResult)
            mutex.lock()
            waitingForStart = false
            mutex.unlock()
            throw EspError(code: configureResult)
        }

        mutex.lock()
        let cancelledBeforeWait = stopped
        mutex.unlock()
        if cancelledBeforeWait {
            unregisterIfNeeded()
            throw EspError.invalidState
        }

        let signalled = signal.wait(milliseconds: 5000)
        if !signalled {
            let _ = esp_ble_gap_stop_advertising()
            unregisterIfNeeded()
            mutex.lock()
            waitingForStart = false
            mutex.unlock()
            logger.error("Timed out waiting for Bluetooth advertising to start")
            throw EspError.timeout
        }

        mutex.lock()
        let wasStopped = stopped
        let failed = pendingErrorCode != 0
        let errorCode = pendingErrorCode
        let succeeded = pendingSuccess
        waitingForStart = false
        mutex.unlock()

        if wasStopped {
            throw EspError.invalidState
        }
        if failed {
            logger.error("Bluetooth advertising failed to start (error \(errorCode))")
            throw EspError(code: errorCode)
        }
        guard succeeded else {
            logger.error("Bluetooth advertising did not start")
            throw EspError.fail
        }
    }

    /// Stops advertising, if active, and unregisters the session.
    ///
    /// Safe to call more than once. Wakes a `start()` waiting for Bluedroid
    /// with `EspError.invalidState` so a concurrent `stop()` cannot wait for
    /// the full start timeout. Does not block waiting for the
    /// `ADV_STOP_COMPLETE_EVT` confirmation.
    func stop() {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        let wasActive = advertisingActive
        let wasWaiting = waitingForStart
        let shouldUnregister = registered
        advertisingActive = false
        waitingForStart = false
        registered = false
        if wasWaiting {
            pendingSuccess = false
            pendingErrorCode = EspError.invalidState.code
        }
        mutex.unlock()

        if shouldUnregister {
            BluetoothController.unregisterAdvertisingSession(
                pointer: Unmanaged.passUnretained(self).toOpaque()
            )
        }
        if wasWaiting {
            signal.send()
        }
        if wasActive {
            let result = esp_ble_gap_stop_advertising()
            if result != EspError.ok.code && result != EspError.invalidState.code {
                Logger(label: "ESPBluetooth").warning(
                    "Failed to stop advertising (error \(result))"
                )
            }
        }
    }

    /// Records that a peer connected and the link layer stopped advertising.
    func handleConnected() {
        mutex.lock()
        advertisingActive = false
        mutex.unlock()
    }

    /// Restarts advertising after a peer disconnects.
    ///
    /// Called from the GATTS callback task; does not wait for completion.
    func restartAfterDisconnect() {
        mutex.lock()
        let canRestart = !stopped && registered && !waitingForStart && !advertisingActive
        mutex.unlock()
        guard canRestart else { return }
        let result = startAdvertisingRequest()
        if result != EspError.ok.code {
            Logger(label: "ESPBluetooth").warning(
                "Failed to restart advertising after disconnect (error \(result))"
            )
        }
    }

    // MARK: - GAP event handling

    func handleGAPEvent(
        event: esp_gap_ble_cb_event_t,
        param: UnsafeMutablePointer<esp_ble_gap_cb_param_t>?
    ) {
        mutex.lock()
        let isStopped = stopped
        mutex.unlock()
        if isStopped {
            return
        }
        switch event {
        case ESP_GAP_BLE_ADV_DATA_SET_COMPLETE_EVT:
            let status = param?.pointee.adv_data_cmpl.status ?? ESP_BT_STATUS_SUCCESS
            if status != ESP_BT_STATUS_SUCCESS {
                failAndUnregister(errorCode: Int32(truncatingIfNeeded: status.rawValue))
                return
            }
            if hasScanResponse {
                let result = configureScanResponse()
                if result != EspError.ok.code {
                    Logger(label: "ESPBluetooth").error(
                        "Failed to configure scan response data (error \(result))"
                    )
                    failAndUnregister(errorCode: result)
                }
            } else {
                let result = startAdvertisingRequest()
                if result != EspError.ok.code {
                    failAndUnregister(errorCode: result)
                }
            }

        case ESP_GAP_BLE_ADV_DATA_RAW_SET_COMPLETE_EVT:
            let status = param?.pointee.adv_data_raw_cmpl.status ?? ESP_BT_STATUS_SUCCESS
            if status != ESP_BT_STATUS_SUCCESS {
                failAndUnregister(errorCode: Int32(truncatingIfNeeded: status.rawValue))
                return
            }
            if hasScanResponse {
                let result = configureScanResponse()
                if result != EspError.ok.code {
                    Logger(label: "ESPBluetooth").error(
                        "Failed to configure scan response data (error \(result))"
                    )
                    failAndUnregister(errorCode: result)
                }
            } else {
                let result = startAdvertisingRequest()
                if result != EspError.ok.code {
                    failAndUnregister(errorCode: result)
                }
            }

        case ESP_GAP_BLE_SCAN_RSP_DATA_RAW_SET_COMPLETE_EVT:
            let status = param?.pointee.scan_rsp_data_raw_cmpl.status ?? ESP_BT_STATUS_SUCCESS
            if status != ESP_BT_STATUS_SUCCESS {
                failAndUnregister(errorCode: Int32(truncatingIfNeeded: status.rawValue))
                return
            }
            let result = startAdvertisingRequest()
            if result != EspError.ok.code {
                failAndUnregister(errorCode: result)
            }

        case ESP_GAP_BLE_SCAN_RSP_DATA_SET_COMPLETE_EVT:
            let status = param?.pointee.scan_rsp_data_cmpl.status ?? ESP_BT_STATUS_SUCCESS
            if status != ESP_BT_STATUS_SUCCESS {
                failAndUnregister(errorCode: Int32(truncatingIfNeeded: status.rawValue))
                return
            }
            let result = startAdvertisingRequest()
            if result != EspError.ok.code {
                failAndUnregister(errorCode: result)
            }

        case ESP_GAP_BLE_ADV_START_COMPLETE_EVT:
            let status = param?.pointee.adv_start_cmpl.status ?? ESP_BT_STATUS_SUCCESS
            if status != ESP_BT_STATUS_SUCCESS {
                failAndUnregister(errorCode: Int32(truncatingIfNeeded: status.rawValue))
                return
            }
            mutex.lock()
            if stopped {
                mutex.unlock()
                return
            }
            advertisingActive = true
            if waitingForStart {
                waitingForStart = false
                pendingSuccess = true
                pendingErrorCode = 0
                mutex.unlock()
                signal.send()
            } else {
                mutex.unlock()
            }

        case ESP_GAP_BLE_ADV_STOP_COMPLETE_EVT:
            mutex.lock()
            advertisingActive = false
            mutex.unlock()

        default:
            break
        }
    }

    // MARK: - Bluedroid helpers

    private func configurePrimaryAdvertising() -> esp_err_t {
        if let rawAdvertisingData = advertisement.rawAdvertisingData {
            return rawAdvertisingData.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_ble_gap_config_adv_data_raw(
                    UnsafeMutablePointer(mutating: buffer.baseAddress),
                    UInt32(buffer.count)
                )
            }
        }
        var advData = esp_ble_adv_data_t()
        advData.set_scan_rsp = false
        advData.include_name = true
        advData.include_txpower = advertisement.includesTransmitPower
        advData.flag = UInt8(ESP_BLE_ADV_FLAG_GEN_DISC | ESP_BLE_ADV_FLAG_BREDR_NOT_SPT)
        return esp_ble_gap_config_adv_data(&advData)
    }

    private func configureScanResponse() -> esp_err_t {
        if let rawScanResponseData = advertisement.rawScanResponseData {
            return rawScanResponseData.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_ble_gap_config_scan_rsp_data_raw(
                    UnsafeMutablePointer(mutating: buffer.baseAddress),
                    UInt32(buffer.count)
                )
            }
        }
        var scanResponse = esp_ble_adv_data_t()
        scanResponse.set_scan_rsp = true
        scanResponse.include_name = false
        scanResponse.include_txpower = false
        scanResponse.service_uuid_len = UInt16(serviceUUIDBytes.count)
        var result: esp_err_t = EspError.ok.code
        let bytes = serviceUUIDBytes
        bytes.withUnsafeBufferPointer { buffer in
            scanResponse.p_service_uuid = UnsafeMutablePointer(mutating: buffer.baseAddress)
            result = esp_ble_gap_config_adv_data(&scanResponse)
        }
        return result
    }

    private func startAdvertisingRequest() -> esp_err_t {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return EspError.invalidState.code
        }
        mutex.unlock()

        var params = esp_ble_adv_params_t()
        params.adv_int_min = 0x20
        params.adv_int_max = 0x40
        switch advertisement.mode {
        case .connectable:
            params.adv_type = ADV_TYPE_IND
        case .scannable:
            params.adv_type = ADV_TYPE_SCAN_IND
        case .nonConnectable:
            params.adv_type = ADV_TYPE_NONCONN_IND
        }
        params.own_addr_type = BLE_ADDR_TYPE_PUBLIC
        params.channel_map = ADV_CHNL_ALL
        params.adv_filter_policy = ADV_FILTER_ALLOW_SCAN_ANY_CON_ANY
        return esp_ble_gap_start_advertising(&params)
    }

    private func failAndUnregister(errorCode: Int32) {
        let normalizedCode = errorCode == 0 ? EspError.fail.code : errorCode
        unregisterIfNeeded()
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        waitingForStart = false
        pendingSuccess = false
        pendingErrorCode = normalizedCode
        mutex.unlock()
        signal.send()
    }

    private func unregisterIfNeeded() {
        mutex.lock()
        let shouldUnregister = registered
        registered = false
        mutex.unlock()
        if shouldUnregister {
            BluetoothController.unregisterAdvertisingSession(
                pointer: Unmanaged.passUnretained(self).toOpaque()
            )
        }
    }
}
