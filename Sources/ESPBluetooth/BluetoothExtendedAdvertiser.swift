import ESPCore

/// A Bluetooth Low Energy extended advertiser.
///
/// `BluetoothExtendedAdvertiser` owns a lease on the SDK's shared Bluetooth
/// controller, configures one or more extended advertising sets described by
/// ``BluetoothExtendedAdvertisingSet`` (each with raw advertising data, an
/// optional raw scan response and optional periodic advertising), and
/// releases the lease in ``stop()`` or `deinit`.
///
/// Extended advertising requires the controller firmware and host stack to be
/// built with BLE 5.0 extended advertising enabled; with a legacy-only build
/// every Bluedroid extended-advertising call fails and ``start()`` throws.
///
/// ```swift
/// let advertiser = try BluetoothExtendedAdvertiser(sets: [
///     BluetoothExtendedAdvertisingSet(
///         parameters: BluetoothExtendedAdvertisingParameters(
///             properties: .nonConnectableNonScannable,
///             intervalMilliseconds: 30,
///             primaryPHY: .oneM,
///             secondaryPHY: .twoM,
///             sid: 0
///         ),
///         advertisingData: [0x02, 0x01, 0x06],
///         periodicParameters: BluetoothPeriodicAdvertisingParameters(intervalMilliseconds: 80),
///         periodicData: [0x02, 0x01, 0x06]
///     )
/// ])
/// try advertiser.start()
/// // ... keep the app running; call stop() when finished
/// ```
///
/// `start()` applies each set's configuration in order (parameters, random
/// address when requested, advertising data, scan response, periodic
/// parameters, periodic data), starts all extended sets together, then
/// starts periodic advertising for each set that uses it, waiting for each
/// Bluedroid confirmation. It throws on the first failure; sets already
/// started are stopped before the error propagates, so a failed `start()`
/// leaves the advertiser stopped but reusable with ``start()``.
public final class BluetoothExtendedAdvertiser {
    private let lease: BluetoothControllerLease
    private let sets: [BluetoothExtendedAdvertisingSet]
    private let controlMutex = ESP.Mutex()
    private let mutex = ESP.Mutex()
    private var session: BluetoothExtendedAdvertisingSession?
    private var stopped = false

    /// Creates an extended advertiser for `sets`.
    ///
    /// Initialization acquires the shared Bluetooth controller (starting the
    /// controller and Bluedroid host if this is the first owner). It does not
    /// apply a GAP device name; put any name in the raw
    /// ``BluetoothExtendedAdvertisingSet/advertisingData`` payloads instead.
    ///
    /// - Parameter sets: The advertising sets to host, in instance order.
    /// - Throws: `EspError.invalidArg` when there are no sets, more than the
    ///   controller's maximum number of sets, an advertising payload exceeds
    ///   255 bytes (or 31 bytes for a legacy set), an extended
    ///   ``BluetoothExtendedAdvertisingProperties/scannable`` set carries
    ///   advertising data, a scan response is present on a set that is not
    ///   scannable, a scan response or periodic payload is empty or exceeds
    ///   its limit, or a set carries periodic data without periodic
    ///   parameters; `EspError` if the controller or Bluedroid fails to
    ///   start. Per-set interval, `sid` and primary PHY ranges are validated
    ///   when ``start()`` is called.
    public init(sets: [BluetoothExtendedAdvertisingSet]) throws(EspError) {
        try BluetoothExtendedAdvertiser.validate(sets)
        self.lease = try BluetoothController.acquire()
        self.sets = sets
    }

    /// Starts every configured advertising set and waits until Bluedroid
    /// confirms each step.
    ///
    /// Calling `start()` while already advertising has no effect. Do not call
    /// it from a Bluetooth callback.
    ///
    /// - Throws: `EspError.invalidArg` if a set's interval, `sid`, primary
    ///   PHY or periodic interval is out of range; `EspError.invalidState`
    ///   if the advertiser was stopped or another (extended) advertisement is
    ///   already active; `EspError.timeout` if Bluedroid does not confirm
    ///   within 5 seconds; `EspError.fail` when Bluedroid reports a non-zero
    ///   status or `EspError` if configuration or starting fails.
    public func start() throws(EspError) {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        if session != nil {
            mutex.unlock()
            return
        }
        let newSession = BluetoothExtendedAdvertisingSession()
        session = newSession
        mutex.unlock()

        do {
            try newSession.register()
            try startSets(using: newSession)
        } catch {
            newSession.stop()
            mutex.lock()
            if session === newSession {
                session = nil
            }
            mutex.unlock()
            throw error
        }
    }

    /// Stops all advertising sets and releases the shared controller lease.
    ///
    /// Idempotent and safe to call from the task that owns the advertiser
    /// (not from a Bluetooth callback). `deinit` calls `stop()` if needed.
    public func stop() {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        let activeSession = session
        session = nil
        mutex.unlock()

        activeSession?.stop()
        controlMutex.lock()
        controlMutex.unlock()
        lease.release()
    }

    deinit {
        stop()
    }

    // MARK: - Configuration

    private func startSets(using session: BluetoothExtendedAdvertisingSession) throws(EspError) {
        for (index, set) in sets.enumerated() {
            let instance = UInt8(index)
            try session.setParameters(
                set.parameters,
                index: instance,
                usesStaticRandomAddress: set.usesStaticRandomAddress
            )
            if set.usesStaticRandomAddress {
                try session.setRandomAddress(index: instance)
            }
            if !set.advertisingData.isEmpty {
                try session.setAdvertisingData(set.advertisingData, index: instance)
            }
            if let scanResponseData = set.scanResponseData {
                try session.setScanResponseData(scanResponseData, index: instance)
            }
        }
        try session.start(instances: sets.indices.map { UInt8($0) })
        for (index, set) in sets.enumerated() where set.periodicParameters != nil {
            let instance = UInt8(index)
            guard let periodicParameters = set.periodicParameters else { continue }
            try session.setPeriodicParameters(periodicParameters, index: instance)
            if let periodicData = set.periodicData {
                try session.setPeriodicData(periodicData, index: instance)
            }
            try session.startPeriodic(index: instance)
        }
    }

    private static func validate(_ sets: [BluetoothExtendedAdvertisingSet]) throws(EspError) {
        let logger = Logger(label: "ESPBluetooth")
        guard !sets.isEmpty else {
            logger.error("BluetoothExtendedAdvertiser needs at least one advertising set")
            throw EspError.invalidArg
        }
        guard sets.count <= Int(EXT_ADV_NUM_SETS_MAX_CONSTRAINT) else {
            logger.error("Too many extended advertising sets (expected at most 10)")
            throw EspError.invalidArg
        }
        for set in sets {
            let properties = set.parameters.properties
            let isLegacy = properties == .legacyConnectable
                || properties == .legacyScannable
                || properties == .legacyNonConnectable
            let isScannableOnly = properties == .scannable
            let acceptsScanResponse = properties == .scannable
                || properties == .legacyConnectable
                || properties == .legacyScannable
            let maxPayloadLength = isLegacy ? 31 : 255
            guard set.advertisingData.count <= maxPayloadLength else {
                logger.error(
                    "Advertising data length \(set.advertisingData.count) exceeds \(maxPayloadLength) bytes"
                )
                throw EspError.invalidArg
            }
            if isScannableOnly && !set.advertisingData.isEmpty {
                logger.error(
                    "A scannable advertising set cannot carry advertising data; put it in scan response data"
                )
                throw EspError.invalidArg
            }
            if let scanResponseData = set.scanResponseData {
                guard acceptsScanResponse else {
                    logger.error(
                        "Scan response data requires a scannable advertising set"
                    )
                    throw EspError.invalidArg
                }
                guard !scanResponseData.isEmpty && scanResponseData.count <= maxPayloadLength else {
                    logger.error(
                        "Invalid scan response data length \(scanResponseData.count) (expected 1...\(maxPayloadLength) bytes)"
                    )
                    throw EspError.invalidArg
                }
            }
            if let periodicData = set.periodicData {
                try BluetoothExtendedAdvertisingSession.validatePayload(
                    periodicData,
                    label: "periodic advertising data"
                )
                guard set.periodicParameters != nil else {
                    logger.error("Periodic advertising data requires periodic parameters")
                    throw EspError.invalidArg
                }
            }
        }
    }
}

/// Maximum number of extended advertising sets one advertiser may host
/// (mirrors the Bluedroid `EXT_ADV_NUM_SETS_MAX` limit without exposing the
/// C constant).
private let EXT_ADV_NUM_SETS_MAX_CONSTRAINT = 10
