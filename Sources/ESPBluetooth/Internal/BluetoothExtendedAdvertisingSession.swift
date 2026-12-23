import CESPBluetooth
import ESPCore

/// Bluedroid `ESP_BLE_GAP_SET_EXT_ADV_PROP_LEGACY_IND` value
/// (`LEGACY | CONNECTABLE | SCANNABLE`): legacy connectable, scannable
/// `ADV_IND` carried by an extended advertising set.
private let EXT_ADV_PROP_LEGACY_IND: UInt16 = 0x0013

/// Bluedroid `ESP_BLE_GAP_SET_EXT_ADV_PROP_LEGACY_SCAN` value
/// (`LEGACY | SCANNABLE`): legacy scannable `ADV_SCAN_IND` carried by an
/// extended advertising set.
private let EXT_ADV_PROP_LEGACY_SCAN: UInt16 = 0x0012

/// Bluedroid `ESP_BLE_GAP_SET_EXT_ADV_PROP_LEGACY_NONCONN` value
/// (`LEGACY`): legacy non-connectable, non-scannable `ADV_NONCONN_IND`
/// carried by an extended advertising set.
private let EXT_ADV_PROP_LEGACY_NONCONN: UInt16 = 0x0010

/// Drives Bluedroid extended and periodic advertising operations for one
/// ``BluetoothExtendedAdvertiser``.
///
/// An instance is registered with ``BluetoothController`` while active; the
/// registry stores an unretained pointer and the owning advertiser keeps the
/// session alive until `stop()` clears the registration.
///
/// Every operation records the completion event it is waiting for, submits the
/// Bluedroid request, and blocks on `signal` until the matching GAP completion
/// event arrives (or the 5 second timeout expires). Completion events that do
/// not match the pending operation are ignored.
final class BluetoothExtendedAdvertisingSession: @unchecked Sendable {
    private enum PendingOperation: Equatable {
        case setParameters(index: UInt8)
        case setRandomAddress(index: UInt8)
        case setAdvertisingData(index: UInt8)
        case setScanResponseData(index: UInt8)
        case start
        case stop
        case setPeriodicParameters(index: UInt8)
        case setPeriodicData(index: UInt8)
        case startPeriodic(index: UInt8)
        case stopPeriodic(index: UInt8)
    }

    private let logger = Logger(label: "ESPBluetooth")
    /// Guards the callback-visible state below. Held only for short state
    /// transitions, never across a Bluedroid call, so GAP completion callbacks
    /// on the BTC task can always acquire it and drain the Bluedroid queue.
    private let mutex = ESP.Mutex()
    /// Serializes Bluedroid request submission against `stop()` teardown
    /// without ever being taken by the GAP callback. A submission may block on
    /// the BTC task queue while holding this lock; `stop()` waits for that
    /// submission to be queued before stopping advertising, and the BTC task
    /// only needs `mutex` (never this lock), so there is no lock inversion.
    private let submissionMutex = ESP.Mutex()
    private let signal = ESP.Signal()

    private var registered = false
    private var stopped = false
    private var waiting = false
    private var pendingOperation: PendingOperation?
    private var pendingSucceeded = false
    private var pendingErrorCode: Int32 = 0
    private var pendingRawStatus: Int32 = 0
    private var startedInstances: [UInt8] = []
    private var periodicInstances: [UInt8] = []
    /// Instances whose extended-advertising start request is in flight (or
    /// confirmed started); `stop()` must stop these too even when Bluedroid
    /// has not yet emitted the start completion event.
    private var requestedStartInstances: [UInt8] = []
    /// Instances whose periodic-advertising start request is in flight (or
    /// confirmed started); `stop()` must stop these too.
    private var requestedPeriodicInstances: [UInt8] = []

    // MARK: - Registration

    /// Registers the session with the shared controller. Must be called once
    /// before any advertising operation.
    func register() throws(EspError) {
        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        if registered {
            mutex.unlock()
            return
        }
        mutex.unlock()

        let pointer = Unmanaged.passUnretained(self).toOpaque()
        try BluetoothController.registerExtendedAdvertisingSession(pointer: pointer)

        mutex.lock()
        if stopped {
            mutex.unlock()
            BluetoothController.unregisterExtendedAdvertisingSession(pointer: pointer)
            throw EspError.invalidState
        }
        registered = true
        mutex.unlock()
    }

    // MARK: - Extended advertising operations

    func setParameters(
        _ parameters: BluetoothExtendedAdvertisingParameters,
        index: UInt8,
        usesStaticRandomAddress: Bool
    ) throws(EspError) {
        let interval = try BluetoothExtendedAdvertisingSession.advertisingInterval(
            milliseconds: parameters.intervalMilliseconds
        )
        guard parameters.sid <= 15 else {
            logger.error("Extended advertising set id \(parameters.sid) is out of range (expected 0...15)")
            throw EspError.invalidArg
        }
        guard parameters.primaryPHY != .twoM else {
            logger.error("The LE 2M PHY cannot be used as the primary advertising PHY")
            throw EspError.invalidArg
        }

        var native = esp_ble_gap_ext_adv_params_t()
        switch parameters.properties {
        case .nonConnectableNonScannable:
            native.type = UInt16(ESP_BLE_GAP_SET_EXT_ADV_PROP_NONCONN_NONSCANNABLE_UNDIRECTED)
        case .connectable:
            native.type = UInt16(ESP_BLE_GAP_SET_EXT_ADV_PROP_CONNECTABLE)
        case .scannable:
            native.type = UInt16(ESP_BLE_GAP_SET_EXT_ADV_PROP_SCANNABLE)
        case .legacyConnectable:
            native.type = EXT_ADV_PROP_LEGACY_IND
        case .legacyScannable:
            native.type = EXT_ADV_PROP_LEGACY_SCAN
        case .legacyNonConnectable:
            native.type = EXT_ADV_PROP_LEGACY_NONCONN
        }
        native.interval_min = interval
        native.interval_max = interval
        native.channel_map = ADV_CHNL_ALL
        native.filter_policy = ADV_FILTER_ALLOW_SCAN_ANY_CON_ANY
        native.primary_phy = UInt8(
            parameters.primaryPHY == .coded
                ? ESP_BLE_GAP_PRI_PHY_CODED
                : ESP_BLE_GAP_PRI_PHY_1M
        )
        switch parameters.secondaryPHY {
        case .oneM:
            native.secondary_phy = UInt8(ESP_BLE_GAP_PHY_1M)
        case .twoM:
            native.secondary_phy = UInt8(ESP_BLE_GAP_PHY_2M)
        case .coded:
            native.secondary_phy = UInt8(ESP_BLE_GAP_PHY_CODED)
        }
        native.own_addr_type = usesStaticRandomAddress
            ? BLE_ADDR_TYPE_RANDOM
            : BLE_ADDR_TYPE_PUBLIC
        native.sid = parameters.sid
        native.scan_req_notif = false
        native.tx_power = Int8(EXT_ADV_TX_PWR_NO_PREFERENCE)

        try perform(.setParameters(index: index)) {
            esp_ble_gap_ext_adv_set_params(index, &native)
        }
    }

    func setRandomAddress(index: UInt8) throws(EspError) {
        try perform(.setRandomAddress(index: index)) {
            shim_ble_gap_ext_adv_create_and_set_random_address(index)
        }
    }

    func setAdvertisingData(_ data: [UInt8], index: UInt8) throws(EspError) {
        try BluetoothExtendedAdvertisingSession.validatePayload(data, label: "advertising data")
        try perform(.setAdvertisingData(index: index)) {
            data.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_ble_gap_config_ext_adv_data_raw(
                    index,
                    UInt16(buffer.count),
                    buffer.baseAddress
                )
            }
        }
    }

    func setScanResponseData(_ data: [UInt8], index: UInt8) throws(EspError) {
        try BluetoothExtendedAdvertisingSession.validatePayload(data, label: "scan response data")
        try perform(.setScanResponseData(index: index)) {
            data.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_ble_gap_config_ext_scan_rsp_data_raw(
                    index,
                    UInt16(buffer.count),
                    buffer.baseAddress
                )
            }
        }
    }

    func start(instances: [UInt8]) throws(EspError) {
        guard !instances.isEmpty && instances.count <= Int(EXT_ADV_NUM_SETS_MAX) else {
            logger.error("Extended advertising start needs 1...\(EXT_ADV_NUM_SETS_MAX) instances")
            throw EspError.invalidArg
        }
        var entries: [esp_ble_gap_ext_adv_t] = []
        entries.reserveCapacity(instances.count)
        for instance in instances {
            var entry = esp_ble_gap_ext_adv_t()
            entry.instance = instance
            entry.duration = 0
            entry.max_events = 0
            entries.append(entry)
        }

        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        for instance in instances where !requestedStartInstances.contains(instance) {
            requestedStartInstances.append(instance)
        }
        mutex.unlock()

        do {
            try perform(.start) {
                entries.withUnsafeBufferPointer { buffer -> esp_err_t in
                    esp_ble_gap_ext_adv_start(UInt8(entries.count), buffer.baseAddress)
                }
            }
        } catch {
            // On timeout the Bluedroid start may still be in flight; keep the
            // requested intents so the following stop() (advertiser rollback)
            // stops those instances. Only synchronous rejection/completed
            // failure clears the intents.
            if error.code != EspError.timeout.code {
                mutex.lock()
                requestedStartInstances.removeAll { instances.contains($0) }
                mutex.unlock()
            }
            throw error
        }

        mutex.lock()
        for instance in instances {
            requestedStartInstances.removeAll { $0 == instance }
            if !stopped && !startedInstances.contains(instance) {
                startedInstances.append(instance)
            }
        }
        mutex.unlock()
    }

    func stop(instances: [UInt8]) throws(EspError) {
        guard !instances.isEmpty && instances.count <= Int(EXT_ADV_NUM_SETS_MAX) else {
            logger.error("Extended advertising stop needs 1...\(EXT_ADV_NUM_SETS_MAX) instances")
            throw EspError.invalidArg
        }
        try perform(.stop) {
            instances.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_ble_gap_ext_adv_stop(UInt8(instances.count), buffer.baseAddress)
            }
        }
        mutex.lock()
        startedInstances.removeAll { instances.contains($0) }
        mutex.unlock()
    }

    // MARK: - Periodic advertising operations

    func setPeriodicParameters(
        _ parameters: BluetoothPeriodicAdvertisingParameters,
        index: UInt8
    ) throws(EspError) {
        let units64 = (UInt64(parameters.intervalMilliseconds) * 1000) / 1250
        guard parameters.intervalMilliseconds >= 8,
              parameters.intervalMilliseconds <= 81918,
              units64 >= 6,
              units64 <= 0xFFFF else {
            logger.error(
                "Invalid periodic advertising interval \(parameters.intervalMilliseconds) ms (expected 8...81918 ms; 7.5 ms minimum representable interval)"
            )
            throw EspError.invalidArg
        }
        var native = esp_ble_gap_periodic_adv_params_t()
        native.interval_min = UInt16(units64)
        native.interval_max = UInt16(units64)
        native.properties = parameters.includesTransmitPower ? 1 : 0
        try perform(.setPeriodicParameters(index: index)) {
            esp_ble_gap_periodic_adv_set_params(index, &native)
        }
    }

    func setPeriodicData(_ data: [UInt8], index: UInt8) throws(EspError) {
        try BluetoothExtendedAdvertisingSession.validatePayload(data, label: "periodic advertising data")
        try perform(.setPeriodicData(index: index)) {
            data.withUnsafeBufferPointer { buffer -> esp_err_t in
                shim_ble_gap_config_periodic_adv_data_raw(index, buffer.baseAddress, UInt16(buffer.count))
            }
        }
    }

    func startPeriodic(index: UInt8) throws(EspError) {
        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        if !requestedPeriodicInstances.contains(index) {
            requestedPeriodicInstances.append(index)
        }
        mutex.unlock()

        do {
            try perform(.startPeriodic(index: index)) {
                shim_ble_gap_periodic_adv_start(index)
            }
        } catch {
            // On timeout the Bluedroid periodic start may still be in flight;
            // keep the intent until stop() stops it (see start(instances:)).
            if error.code != EspError.timeout.code {
                mutex.lock()
                requestedPeriodicInstances.removeAll { $0 == index }
                mutex.unlock()
            }
            throw error
        }

        mutex.lock()
        requestedPeriodicInstances.removeAll { $0 == index }
        if !stopped && !periodicInstances.contains(index) {
            periodicInstances.append(index)
        }
        mutex.unlock()
    }

    func stopPeriodic(index: UInt8) throws(EspError) {
        try perform(.stopPeriodic(index: index)) {
            esp_ble_gap_periodic_adv_stop(index)
        }
        mutex.lock()
        periodicInstances.removeAll { $0 == index }
        requestedPeriodicInstances.removeAll { $0 == index }
        mutex.unlock()
    }

    // MARK: - Teardown

    /// Stops any active or start-requested periodic and extended advertising
    /// sets, unregisters the session and wakes a blocked operation with
    /// `EspError.invalidState`.
    ///
    /// Includes instances whose start request is still in flight, because
    /// Bluedroid may complete that start after `stop()` returns. Safe to call
    /// more than once. Does not wait for stop-completion events.
    func stop() {
        // Wait for any in-flight request submission to be queued before
        // snapshotting and stopping: a start request cannot be issued after
        // stop() begins, and a request submitted just before stop() is
        // covered by the intents below and stopped after it is queued.
        submissionMutex.lock()
        mutex.lock()
        if stopped {
            mutex.unlock()
            submissionMutex.unlock()
            return
        }
        stopped = true
        let wasWaiting = waiting
        let shouldUnregister = registered
        var periodic = periodicInstances
        for index in requestedPeriodicInstances where !periodic.contains(index) {
            periodic.append(index)
        }
        var started = startedInstances
        for instance in requestedStartInstances where !started.contains(instance) {
            started.append(instance)
        }
        periodicInstances.removeAll()
        requestedPeriodicInstances.removeAll()
        startedInstances.removeAll()
        requestedStartInstances.removeAll()
        pendingOperation = nil
        waiting = false
        registered = false
        if wasWaiting {
            pendingSucceeded = false
            pendingErrorCode = EspError.invalidState.code
            pendingRawStatus = 0
        }
        mutex.unlock()

        defer { submissionMutex.unlock() }

        if shouldUnregister {
            BluetoothController.unregisterExtendedAdvertisingSession(
                pointer: Unmanaged.passUnretained(self).toOpaque()
            )
        }
        if wasWaiting {
            signal.send()
        }
        for index in periodic {
            let result = esp_ble_gap_periodic_adv_stop(index)
            if result != EspError.ok.code && result != EspError.invalidState.code {
                logger.warning("Failed to stop periodic advertising (error \(result))")
            }
        }
        if !started.isEmpty {
            let instances = started
            let result = instances.withUnsafeBufferPointer { buffer -> esp_err_t in
                esp_ble_gap_ext_adv_stop(UInt8(instances.count), buffer.baseAddress)
            }
            if result != EspError.ok.code && result != EspError.invalidState.code {
                logger.warning("Failed to stop extended advertising (error \(result))")
            }
        }
    }

    // MARK: - GAP event handling

    /// Routes GAP completion events from the Bluedroid task to the pending
    /// operation.
    func handleGAPEvent(
        event: esp_gap_ble_cb_event_t,
        param: UnsafeMutablePointer<esp_ble_gap_cb_param_t>?
    ) {
        let operation: PendingOperation
        let status: esp_bt_status_t
        switch event {
        case ESP_GAP_BLE_EXT_ADV_SET_PARAMS_COMPLETE_EVT:
            let value = param?.pointee.ext_adv_set_params
            operation = .setParameters(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_EXT_ADV_SET_RAND_ADDR_COMPLETE_EVT:
            let value = param?.pointee.ext_adv_set_rand_addr
            operation = .setRandomAddress(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_EXT_ADV_DATA_SET_COMPLETE_EVT:
            let value = param?.pointee.ext_adv_data_set
            operation = .setAdvertisingData(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_EXT_SCAN_RSP_DATA_SET_COMPLETE_EVT:
            let value = param?.pointee.scan_rsp_set
            operation = .setScanResponseData(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_EXT_ADV_START_COMPLETE_EVT:
            operation = .start
            status = param?.pointee.ext_adv_start.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_EXT_ADV_STOP_COMPLETE_EVT:
            operation = .stop
            status = param?.pointee.ext_adv_stop.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_PERIODIC_ADV_SET_PARAMS_COMPLETE_EVT:
            let value = param?.pointee.peroid_adv_set_params
            operation = .setPeriodicParameters(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_PERIODIC_ADV_DATA_SET_COMPLETE_EVT:
            let value = param?.pointee.period_adv_data_set
            operation = .setPeriodicData(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_PERIODIC_ADV_START_COMPLETE_EVT:
            let value = param?.pointee.period_adv_start
            operation = .startPeriodic(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        case ESP_GAP_BLE_PERIODIC_ADV_STOP_COMPLETE_EVT:
            let value = param?.pointee.period_adv_stop
            operation = .stopPeriodic(index: value?.instance ?? 0)
            status = value?.status ?? ESP_BT_STATUS_SUCCESS
        default:
            return
        }

        let succeeded = status == ESP_BT_STATUS_SUCCESS
        let rawStatus = Int32(truncatingIfNeeded: status.rawValue)

        mutex.lock()
        if stopped || !registered {
            mutex.unlock()
            return
        }
        guard waiting, pendingOperation == operation else {
            mutex.unlock()
            return
        }
        waiting = false
        pendingSucceeded = succeeded
        pendingErrorCode = succeeded ? 0 : EspError.fail.code
        pendingRawStatus = succeeded ? 0 : rawStatus
        mutex.unlock()
        signal.send()
    }

    // MARK: - Request/response plumbing

    /// Submits a Bluedroid request, waits for its matching completion event
    /// and throws when the request is rejected, fails, times out or the session
    /// is stopped.
    private func perform(
        _ operation: PendingOperation,
        _ request: () -> esp_err_t
    ) throws(EspError) {
        // Hold only `submissionMutex` across the Bluedroid call (never the
        // callback `mutex`): `request()` may block on the BTC queue, and the
        // BTC task must be able to deliver GAP events via `handleGAPEvent`,
        // which only takes `mutex`. `stop()` takes `submissionMutex` before
        // snapshotting/stopping, so it cannot overtake an in-flight start
        // submission, while state/callback transitions still use `mutex`.
        submissionMutex.lock()
        mutex.lock()
        if stopped {
            mutex.unlock()
            submissionMutex.unlock()
            throw EspError.invalidState
        }
        waiting = true
        pendingOperation = operation
        pendingSucceeded = false
        pendingErrorCode = 0
        pendingRawStatus = 0
        mutex.unlock()

        let requestResult = request()
        guard requestResult == EspError.ok.code else {
            mutex.lock()
            waiting = false
            pendingOperation = nil
            mutex.unlock()
            submissionMutex.unlock()
            logger.error("Extended advertising request was rejected (error \(requestResult))")
            throw EspError(code: requestResult)
        }
        submissionMutex.unlock()

        let signalled = signal.wait(milliseconds: 5000)
        mutex.lock()
        let wasStopped = stopped
        let succeeded = pendingSucceeded
        let errorCode = pendingErrorCode
        let rawStatus = pendingRawStatus
        pendingOperation = nil
        pendingSucceeded = false
        pendingErrorCode = 0
        pendingRawStatus = 0
        mutex.unlock()

        if !signalled {
            mutex.lock()
            waiting = false
            if pendingOperation == operation {
                pendingOperation = nil
            }
            mutex.unlock()
            logger.error("Timed out waiting for an extended advertising completion event")
            throw EspError.timeout
        }
        if wasStopped {
            throw EspError.invalidState
        }
        if !succeeded {
            if rawStatus != 0 {
                logger.error("Extended advertising operation failed (Bluedroid status \(rawStatus))")
            } else {
                logger.error("Extended advertising operation failed")
            }
            throw EspError(code: errorCode == 0 ? EspError.fail.code : errorCode)
        }
    }

    // MARK: - Validation

    /// Converts an advertising interval in milliseconds to 0.625 ms units and
    /// validates the 20 ms minimum and 24-bit maximum.
    static func advertisingInterval(milliseconds: UInt32) throws(EspError) -> UInt32 {
        let units = (UInt64(milliseconds) * 1000) / 625
        guard milliseconds >= 20, units <= 0xFFFFFF else {
            Logger(label: "ESPBluetooth").error(
                "Invalid extended advertising interval \(milliseconds) ms (expected 20...10485759 ms)"
            )
            throw EspError.invalidArg
        }
        return UInt32(units)
    }

    /// Validates a raw extended or periodic advertising payload.
    static func validatePayload(_ data: [UInt8], label: String) throws(EspError) {
        guard data.count >= 1 && data.count <= 255 else {
            Logger(label: "ESPBluetooth").error(
                "Invalid \(label) length \(data.count) (expected 1...255 bytes)"
            )
            throw EspError.invalidArg
        }
    }
}
