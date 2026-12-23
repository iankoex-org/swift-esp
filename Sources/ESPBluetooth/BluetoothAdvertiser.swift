import ESPCore

/// A basic Bluetooth Low Energy legacy advertiser.
///
/// `BluetoothAdvertiser` owns a lease on the SDK's shared Bluetooth
/// controller, advertises the legacy advertisement described by
/// ``BluetoothAdvertisement`` (a structured name and optional scan-response
/// service UUID, or raw beacon payloads in a chosen advertising mode), and
/// releases the lease in ``stop()`` or `deinit`. It can coexist with other
/// `ESPBluetooth` objects that share the controller; only one object may
/// advertise at a time.
///
/// ```swift
/// let advertiser = try BluetoothAdvertiser(name: "Swift-ESP")
/// try advertiser.start()
/// // ... keep the app running; call stop() when finished
/// ```
///
/// `start()` blocks until Bluedroid confirms that advertising has started and
/// throws when it fails. No connect/disconnect callbacks are delivered by a
/// plain advertiser; use ``BluetoothPeripheral`` for a GATT server with
/// connection and write callbacks.
public final class BluetoothAdvertiser {
    private let lease: BluetoothControllerLease
    private let advertisement: BluetoothAdvertisement
    private let controlMutex = ESP.Mutex()
    private let mutex = ESP.Mutex()
    private var session: BluetoothAdvertisingSession?
    private var stopped = false

    /// The name this advertiser broadcasts.
    public let name: String

    /// Creates an advertiser for `advertisement`.
    ///
    /// Initialization acquires the shared Bluetooth controller (starting the
    /// controller and Bluedroid host if this is the first owner) and applies
    /// the device name.
    ///
    /// - Parameter advertisement: Local name, optional scan-response service
    ///   UUID, advertising mode and optional raw legacy advertising/scan
    ///   response payloads.
    /// - Throws: `EspError.invalidArg` when the advertisement name is empty or
    ///   too long, or more than one service UUID is requested; `EspError` if
    ///   the controller or Bluedroid fails to start or the name is rejected.
    public init(advertisement: BluetoothAdvertisement) throws(EspError) {
        try BluetoothAdvertisingSession.validate(advertisement)
        let lease = try BluetoothController.acquire()
        self.lease = lease
        self.advertisement = advertisement
        self.name = advertisement.name
        do {
            try BluetoothController.setDeviceName(advertisement.name)
        } catch {
            lease.release()
            throw error
        }
    }

    /// Creates an advertiser that broadcasts `name` and, optionally, one
    /// service UUID in the scan response.
    ///
    /// - Parameters:
    ///   - name: Local name to advertise (1 to 26 UTF-8 bytes).
    ///   - serviceUUIDs: Service UUIDs for the scan response (currently at
    ///     most one).
    /// - Throws: `EspError` as described for
    ///   ``init(advertisement:)``.
    public convenience init(
        name: String,
        serviceUUIDs: [BluetoothUUID] = []
    ) throws(EspError) {
        try self.init(
            advertisement: BluetoothAdvertisement(name: name, serviceUUIDs: serviceUUIDs)
        )
    }

    /// Starts advertising and waits until Bluedroid confirms the start.
    ///
    /// Calling `start()` while already advertising has no effect. `start()`
    /// blocks the calling task for the short configuration handshake
    /// (typically a few milliseconds). Do not call it from a Bluetooth
    /// callback.
    ///
    /// - Throws: `EspError.invalidState` if the advertiser was stopped or
    ///   another advertisement is already active; `EspError.timeout` if
    ///   Bluedroid does not confirm the start within 5 seconds; `EspError` if
    ///   the advertising payload is rejected or advertising fails to start.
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
        let newSession = BluetoothAdvertisingSession(advertisement: advertisement)
        session = newSession
        mutex.unlock()

        do {
            try newSession.start()
        } catch {
            mutex.lock()
            if session === newSession {
                session = nil
            }
            mutex.unlock()
            throw error
        }
    }

    /// Stops advertising and releases the shared controller lease.
    ///
    /// Idempotent and safe to call from the task that owns the advertiser
    /// (not from a Bluetooth callback). Marks the advertiser stopped and
    /// cancels/wakes an in-flight `start()` before waiting for the start
    /// teardown to release `controlMutex`, so the controller lease is never
    /// released while `start()` is still using the Bluetooth stack. `deinit`
    /// calls `stop()` if needed.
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
}
