import CESPBluetooth
import ESPCore

private struct CharacteristicRecord {
    let uuid: BluetoothUUID
    let properties: GATTCharacteristicProperties
    let maximumValueLength: Int
    var currentValue: [UInt8]
    var valueHandle: UInt16
    var cccdHandle: UInt16
}

private struct WriteHandlerBox {
    let characteristic: BluetoothUUID
    let handler: (BluetoothPeerIdentifier, [UInt8]) -> Void
}

/// A Bluetooth Low Energy GATT peripheral (server) that exposes one primary
/// service and advertises it.
///
/// `BluetoothPeripheral` owns a lease on the SDK's shared Bluetooth
/// controller. Typical use:
///
/// ```swift
/// let peripheral = try BluetoothPeripheral(name: "BleUart-BBEA")
/// let receiveCharacteristic = GATTCharacteristic(
///     uuid: receiveUUID,
///     properties: [.write, .writeWithoutResponse]
/// )
/// let transmitCharacteristic = GATTCharacteristic(uuid: transmitUUID, properties: [.notify])
/// peripheral.onWrite(to: receiveUUID) { peer, data in
///     logger.info("receive from \(peer.address): \(data.count) bytes")
///     try? peripheral.notify(transmitUUID, value: data)
/// }
/// try peripheral.addService(GATTService(uuid: serviceUUID, characteristics: [
///     receiveCharacteristic,
///     transmitCharacteristic,
/// ]))
/// try peripheral.startAdvertising()
/// ```
///
/// The peripheral currently supports one connected peer at a time: the
/// connection id, peer address and prepared-write reassembly buffer are
/// per-peripheral state, not per-connection state.
///
/// Callback rules:
/// - `onConnect`, `onDisconnect` and `onWrite` closures run on the Bluedroid
///   BTC task, never in an ISR. Keep them short; do not block and do not call
///   ``stop()``, ``addService(_:)`` or ``startAdvertising()`` from inside a
///   handler. ``notify(_:value:confirmationRequired:)`` **is** callback-safe
///   and may be called from a handler (it uses the short state/notification
///   locks and never waits on the teardown/control lock or BTC events).
/// - Registering a handler replaces the previous handler for the same
///   characteristic (or connection event). Handlers are released by
///   ``stop()``.
/// - A handler that captures the peripheral (for example an `onWrite` closure
///   calling ``notify(_:value:confirmationRequired:)``) creates a retain cycle
///   between the peripheral and its handler storage. Call ``stop()`` on the
///   owning task to release the handlers and the controller lease when the
///   peripheral is no longer needed (including on error/exit paths).
///
/// ``addService(_:)`` and ``startAdvertising()`` block the calling task for
/// the brief Bluedroid configuration handshake (typically a few
/// milliseconds, bounded by a 5 second timeout). Public blocking operations
/// (`addService`, `startAdvertising`) and the teardown portion of ``stop()``
/// are serialized; ``stop()`` cancels an in-flight `addService` or
/// `startAdvertising` and waits for it to finish cleanup before releasing the
/// shared controller lease.
public final class BluetoothPeripheral {
    private enum ServiceState {
        case none
        case preparing
        case registering
        case cancelling
        case ready
    }

    /// The local name advertised and reported as the GAP Device Name.
    public let name: String

    private let logger = Logger(label: "ESPBluetooth")
    private let lease: BluetoothControllerLease
    private let signal = ESP.Signal()
    private let creationSignal = ESP.Signal()
    private let controlMutex = ESP.Mutex()
    private let notificationMutex = ESP.Mutex()
    private let mutex = ESP.Mutex()

    private var stopped = false
    private var serviceState: ServiceState = .none
    private var table: OpaquePointer?
    private var appID: UInt16 = 0
    private var gattsIf: UInt8 = 0xFF
    private var tableReady = false
    private var registrationErrorCode: Int32?
    private var creationQueued = false
    private var creationFinished = false
    private var serviceUUID: BluetoothUUID?
    private var characteristics: [CharacteristicRecord] = []

    private var connectionID: UInt16?
    private var peer: BluetoothPeerIdentifier?
    private var connectHandler: ((BluetoothPeerIdentifier) -> Void)?
    private var disconnectHandler: ((BluetoothPeerIdentifier) -> Void)?
    private var writeHandlers: [WriteHandlerBox] = []

    private var preparedCharacteristicIndex: Int?
    private var preparedValue: [UInt8] = []
    private var preparedWriteInvalid = false

    private var advertisingSession: BluetoothAdvertisingSession?

    /// Creates a peripheral with the given local name.
    ///
    /// Initialization acquires the shared Bluetooth controller (starting the
    /// controller and Bluedroid host if this is the first owner) and applies
    /// the device name.
    ///
    /// - Parameter name: Local name to advertise (1 to 26 UTF-8 bytes).
    /// - Throws: `EspError.invalidArg` when `name` is empty or longer than 26
    ///   UTF-8 bytes; `EspError` if the controller or Bluedroid fails to start
    ///   or the name is rejected.
    public init(name: String) throws(EspError) {
        let length = name.utf8.count
        guard length >= 1 && length <= 26 else {
            logger.error("Invalid Bluetooth peripheral name length \(length) (expected 1...26)")
            throw EspError.invalidArg
        }
        let lease = try BluetoothController.acquire()
        self.lease = lease
        self.name = name
        do {
            try BluetoothController.setDeviceName(name)
        } catch {
            lease.release()
            throw error
        }
    }

    // MARK: - GATT service

    /// Builds and starts the peripheral's primary GATT service.
    ///
    /// The service must contain 1 to 8 characteristics with unique UUIDs.
    /// Each characteristic needs at least one supported property, a maximum
    /// value length between 1 and 512 bytes, and an initial value no longer
    /// than that maximum. A client characteristic configuration descriptor
    /// (CCCD) is added automatically for characteristics with ``notify`` or
    /// ``indicate``.
    ///
    /// This blocks until Bluedroid has created the attribute table, the SDK
    /// has sent the service start request and recorded the characteristic
    /// handles (bounded by a 5 second timeout). It does not wait for
    /// Bluedroid's `ESP_GATTS_START_EVT`; `esp_ble_gatts_start_service()` is
    /// called synchronously after `CREAT_ATTR_TAB_EVT`. A peripheral hosts one
    /// service and one connected peer at a time; call this once before
    /// ``startAdvertising()``.
    ///
    /// `addService(_:)` is serialized with ``stop()`` and
    /// ``startAdvertising()``. If ``stop()`` is called
    /// concurrently, this call stops waiting, unregisters the application,
    /// waits for any in-flight attribute-table creation to finish, destroys
    /// the table exactly once and throws `EspError.invalidState`.
    ///
    /// - Parameter service: The primary service and its characteristics.
    /// - Throws: `EspError.invalidArg` when the service definition is
    ///   invalid (including duplicate characteristic UUIDs);
    ///   `EspError.invalidState` when the peripheral was stopped, already has
    ///   or is setting up a service, or the controller is tearing down;
    ///   `EspError.timeout` when Bluedroid does not confirm the table within 5
    ///   seconds; `EspError` when Bluedroid rejects the table or fails to
    ///   start the service.
    public func addService(_ service: GATTService) throws(EspError) {
        guard validate(service) else {
            throw EspError.invalidArg
        }

        controlMutex.lock()
        defer { controlMutex.unlock() }

        // Discard any semaphore grants left from an earlier attempt/stop so a
        // retry never mistakes a stale grant for the current registration.
        drainPendingSignals()

        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        guard serviceState == .none else {
            mutex.unlock()
            logger.error("BluetoothPeripheral already has a service")
            throw EspError.invalidState
        }
        serviceState = .preparing
        mutex.unlock()

        guard let newTable = shim_ble_gatt_table_create() else {
            abandonPreparingService()
            logger.error("Failed to allocate the GATT attribute table")
            throw EspError.noMem
        }

        let serviceWireBytes = service.uuid.wireBytes
        let setResult = serviceWireBytes.withUnsafeBufferPointer { buffer -> esp_err_t in
            shim_ble_gatt_table_set_service(newTable, buffer.baseAddress, UInt8(buffer.count))
        }
        guard setResult == EspError.ok.code else {
            shim_ble_gatt_table_destroy(newTable)
            abandonPreparingService()
            logger.error("Failed to set the GATT service UUID (error \(setResult))")
            throw EspError(code: setResult)
        }

        var records: [CharacteristicRecord] = []
        records.reserveCapacity(service.characteristics.count)
        for characteristic in service.characteristics {
            let wireBytes = characteristic.uuid.wireBytes
            let initialValue = characteristic.initialValue
            let permissions = BluetoothPeripheral.permissions(for: characteristic.properties)
            let result = wireBytes.withUnsafeBufferPointer { uuidBuffer -> esp_err_t in
                initialValue.withUnsafeBufferPointer { valueBuffer -> esp_err_t in
                    shim_ble_gatt_table_add_characteristic(
                        newTable,
                        uuidBuffer.baseAddress,
                        UInt8(uuidBuffer.count),
                        UInt16(characteristic.properties.rawValue),
                        permissions,
                        UInt16(characteristic.maximumValueLength),
                        valueBuffer.baseAddress,
                        UInt16(valueBuffer.count)
                    )
                }
            }
            guard result == EspError.ok.code else {
                shim_ble_gatt_table_destroy(newTable)
                abandonPreparingService()
                logger.error("Failed to add GATT characteristic (error \(result))")
                throw EspError(code: result)
            }
            records.append(
                CharacteristicRecord(
                    uuid: characteristic.uuid,
                    properties: characteristic.properties,
                    maximumValueLength: characteristic.maximumValueLength,
                    currentValue: characteristic.initialValue,
                    valueHandle: 0,
                    cccdHandle: 0
                )
            )
        }

        let pointer = Unmanaged.passUnretained(self).toOpaque()
        mutex.lock()
        if stopped {
            if serviceState == .preparing {
                serviceState = .none
            }
            mutex.unlock()
            shim_ble_gatt_table_destroy(newTable)
            throw EspError.invalidState
        }
        guard let allocatedAppID = BluetoothController.registerServer(pointer: pointer) else {
            serviceState = .none
            mutex.unlock()
            shim_ble_gatt_table_destroy(newTable)
            logger.error("Bluetooth controller is not available for GATT registration")
            throw EspError.invalidState
        }
        table = newTable
        appID = allocatedAppID
        gattsIf = 0xFF
        serviceUUID = service.uuid
        characteristics = records
        serviceState = .registering
        tableReady = false
        registrationErrorCode = nil
        creationQueued = false
        creationFinished = false
        mutex.unlock()

        let registerResult = esp_ble_gatts_app_register(allocatedAppID)
        guard registerResult == EspError.ok.code else {
            cleanupRegisteringService(table: newTable, appID: allocatedAppID)
            logger.error("Failed to register the GATT application (error \(registerResult))")
            throw EspError(code: registerResult)
        }

        let completed = waitForServiceRegistration(timeoutMilliseconds: 5000)

        mutex.lock()
        let wasStopped = stopped
        let errorCode = registrationErrorCode
        let ready = tableReady
        mutex.unlock()

        if wasStopped {
            cleanupRegisteringService(table: newTable, appID: allocatedAppID)
            logger.warning("GATT service registration cancelled by stop")
            throw EspError.invalidState
        }
        if let errorCode {
            cleanupRegisteringService(table: newTable, appID: allocatedAppID)
            logger.error("GATT service registration failed (error \(errorCode))")
            throw EspError(code: errorCode)
        }
        if ready {
            mutex.lock()
            if stopped {
                mutex.unlock()
                cleanupRegisteringService(table: newTable, appID: allocatedAppID)
                logger.warning("GATT service registration cancelled by stop")
                throw EspError.invalidState
            }
            serviceState = .ready
            tableReady = true
            mutex.unlock()
            return
        }

        cleanupRegisteringService(table: newTable, appID: allocatedAppID)
        if !completed {
            logger.error("Timed out waiting for GATT service registration")
            throw EspError.timeout
        }
        logger.error("GATT service registration did not complete")
        throw EspError.fail
    }

    // MARK: - Advertising

    /// Starts advertising the peripheral's name and its service UUID in the
    /// scan response.
    ///
    /// Blocks until Bluedroid confirms that advertising has started. Calling
    /// it while already advertising has no effect. Advertising restarts
    /// automatically after a connected peer disconnects (unless ``stop()`` was
    /// called).
    ///
    /// - Throws: `EspError.invalidState` when the peripheral was stopped, has
    ///   no registered service yet, or another advertisement is active;
    ///   `EspError.timeout` when Bluedroid does not confirm the start within 5
    ///   seconds; `EspError` when configuring or starting advertising fails.
    public func startAdvertising() throws(EspError) {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        if advertisingSession != nil {
            mutex.unlock()
            return
        }
        guard serviceState == .ready, tableReady, let serviceUUID else {
            mutex.unlock()
            logger.error("Add a GATT service before starting advertising")
            throw EspError.invalidState
        }
        let advertisement = BluetoothAdvertisement(
            name: name,
            serviceUUIDs: [serviceUUID]
        )
        let newSession = BluetoothAdvertisingSession(advertisement: advertisement)
        advertisingSession = newSession
        mutex.unlock()

        do {
            try newSession.start()
        } catch {
            mutex.lock()
            if advertisingSession === newSession {
                advertisingSession = nil
            }
            mutex.unlock()
            throw error
        }
    }

    // MARK: - Connection and write callbacks

    /// Registers the handler called when a peer connects.
    ///
    /// The handler runs on the Bluedroid BTC task, never in an ISR. Keep it
    /// short and do not block or call ``stop()``, ``addService(_:)`` or
    /// ``startAdvertising()`` from it (``notify(_:value:confirmationRequired:)``
    /// is callback-safe). Registering a new handler replaces the previous one;
    /// the handler is released by ``stop()``.
    ///
    /// - Parameter handler: Receives the connected peer's address.
    public func onConnect(_ handler: @escaping (BluetoothPeerIdentifier) -> Void) {
        mutex.lock()
        if !stopped {
            connectHandler = handler
        }
        mutex.unlock()
    }

    /// Registers the handler called when the connected peer disconnects.
    ///
    /// The handler runs on the Bluedroid BTC task, never in an ISR. Keep it
    /// short and do not block or call ``stop()``, ``addService(_:)`` or
    /// ``startAdvertising()`` from it (``notify(_:value:confirmationRequired:)``
    /// is callback-safe). Registering a new handler replaces the previous one;
    /// the handler is released by ``stop()``. Advertising restarts after this
    /// handler returns.
    ///
    /// - Parameter handler: Receives the disconnected peer's address.
    public func onDisconnect(_ handler: @escaping (BluetoothPeerIdentifier) -> Void) {
        mutex.lock()
        if !stopped {
            disconnectHandler = handler
        }
        mutex.unlock()
    }

    /// Registers the handler called when a peer writes the characteristic
    /// with UUID `characteristic`.
    ///
    /// The handler runs on the Bluedroid BTC task, never in an ISR. Keep it
    /// short and do not block or call ``stop()``, ``addService(_:)`` or
    /// ``startAdvertising()`` from it (``notify(_:value:confirmationRequired:)``
    /// is callback-safe). Prepared (long) writes for the connected peer are
    /// reassembled and delivered once when the peer executes the write queue.
    /// Registering
    /// a handler for the same UUID replaces the previous one; handlers are
    /// released by ``stop()``.
    ///
    /// A handler that captures the peripheral creates a retain cycle with the
    /// peripheral's handler storage; call ``stop()`` to release it.
    ///
    /// - Parameters:
    ///   - characteristic: UUID of a writable characteristic in the
    ///     registered service.
    ///   - handler: Receives the writing peer's address and the written bytes.
    public func onWrite(
        to characteristic: BluetoothUUID,
        _ handler: @escaping (BluetoothPeerIdentifier, [UInt8]) -> Void
    ) {
        mutex.lock()
        if !stopped {
            let box = WriteHandlerBox(characteristic: characteristic, handler: handler)
            if let index = writeHandlers.firstIndex(where: { $0.characteristic == characteristic }) {
                writeHandlers[index] = box
            } else {
                writeHandlers.append(box)
            }
        }
        mutex.unlock()
    }

    // MARK: - Notifications

    /// Sends a notification (or indication) for a characteristic to the
    /// connected peer.
    ///
    /// The characteristic must be part of the registered service and have the
    /// ``GATTCharacteristicProperties/notify`` property (or
    /// ``GATTCharacteristicProperties/indicate`` when
    /// `confirmationRequired` is `true`). `value` must contain 1 to
    /// `maximumValueLength` bytes. The peer must have enabled notifications
    /// by writing the characteristic's CCCD; the SDK does not gate sends on
    /// the CCCD value, so a peer that has not subscribed may ignore them.
    ///
    /// - Parameters:
    ///   - characteristic: UUID of the notifying characteristic.
    ///   - value: Payload bytes to send.
    ///   - confirmationRequired: `false` sends a notification; `true` sends
    ///     an indication that requires an ATT confirmation. Defaults to
    ///     `false`.
    /// This method is **callback-safe**: it may be called from `onConnect`,
    /// `onDisconnect` or `onWrite` on the Bluedroid BTC task. It briefly holds
    /// the notification fence and the state lock (`mutex`) to snapshot the
    /// characteristic handle and connection id, releases the state lock, and
    /// calls `esp_ble_gatts_send_indicate` outside it; it never waits on
    /// `controlMutex`, BTC events or teardown. The notification fence lets
    /// ``stop()`` wait for an in-flight send before unregistering the service
    /// and releasing the controller lease, while calls after ``stop()`` (or
    /// before the service is ready) throw `EspError.invalidState` without
    /// touching Bluedroid.
    ///
    /// - Throws: `EspError.invalidState` when the peripheral was stopped, its
    ///   service is not ready or no peer is connected; `EspError.invalidArg`
    ///   when the characteristic is unknown, does not support the requested
    ///   operation, or the value length is out of range; `EspError` if
    ///   Bluedroid rejects the send.
    public func notify(
        _ characteristic: BluetoothUUID,
        value: [UInt8],
        confirmationRequired: Bool = false
    ) throws(EspError) {
        // Lock order: notificationMutex -> mutex. `stop()` sets `stopped`
        // under `mutex` first, then fences notificationMutex (without holding
        // `mutex` or any BTC-waiting lock), so this path never blocks behind
        // stop's controlMutex/teardown and cannot deadlock on the BTC task.
        notificationMutex.lock()
        defer { notificationMutex.unlock() }

        mutex.lock()
        if stopped || serviceState != .ready {
            mutex.unlock()
            throw EspError.invalidState
        }
        guard let index = characteristics.firstIndex(where: { $0.uuid == characteristic }) else {
            mutex.unlock()
            logger.error("Unknown GATT characteristic \(characteristic.uuidString)")
            throw EspError.invalidArg
        }
        let record = characteristics[index]
        let supportsNotify = record.properties.contains(.notify)
        let supportsIndicate = record.properties.contains(.indicate)
        guard confirmationRequired ? supportsIndicate : supportsNotify else {
            mutex.unlock()
            logger.error("Characteristic does not support the requested notification type")
            throw EspError.invalidArg
        }
        guard record.valueHandle != 0 else {
            mutex.unlock()
            throw EspError.invalidState
        }
        guard let connectionID else {
            mutex.unlock()
            logger.warning("Cannot notify: no peer is connected")
            throw EspError.invalidState
        }
        guard !value.isEmpty && value.count <= record.maximumValueLength else {
            mutex.unlock()
            logger.error("Invalid notification length \(value.count)")
            throw EspError.invalidArg
        }
        let gattsIf = self.gattsIf
        mutex.unlock()

        var payload = value
        let result = payload.withUnsafeMutableBufferPointer { buffer -> esp_err_t in
            esp_ble_gatts_send_indicate(
                gattsIf,
                connectionID,
                record.valueHandle,
                UInt16(buffer.count),
                buffer.baseAddress,
                confirmationRequired
            )
        }
        guard result == EspError.ok.code else {
            logger.error("Failed to send notification (error \(result))")
            throw EspError(code: result)
        }
    }

    // MARK: - Teardown

    /// Stops advertising, unregisters the GATT application, releases any
    /// service table and releases the shared Bluetooth controller lease.
    ///
    /// Idempotent. Safe to call from the task that owns the peripheral (not
    /// from a Bluetooth callback). `stop()` marks the peripheral stopped,
    /// wakes/cancels any in-flight `addService` or `startAdvertising` call,
    /// waits for that call to finish its own cleanup, and lets any in-flight
    /// `notify` finish before unregistering the service. The GATT table is
    /// destroyed by exactly one owner and never while Bluedroid may still
    /// reference its buffers. If a `stop()` happens before
    /// Bluedroid has reported the GATT interface (`REG_EVT`), the pending
    /// callback entry is removed from the SDK registry (so late events are
    /// ignored) and the service table is destroyed without calling
    /// `esp_ble_gatts_app_unregister`, because no GATT interface id exists
    /// yet to unregister; the controller teardown cleans up the Bluedroid
    /// registration when the last lease is released.
    ///
    /// `deinit` calls `stop()` if needed.
    public func stop() {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        let session = advertisingSession
        advertisingSession = nil
        let stateAtStop = serviceState
        if stateAtStop == .registering {
            // Wake a concurrent addService waiting on the registration
            // handshake so it can run its single-owner cleanup and release
            // controlMutex.
            signal.send()
        }
        connectionID = nil
        peer = nil
        connectHandler = nil
        disconnectHandler = nil
        writeHandlers = []
        preparedCharacteristicIndex = nil
        preparedValue = []
        preparedWriteInvalid = false
        mutex.unlock()

        session?.stop()

        // Serialize teardown with in-flight addService/startAdvertising/notify.
        // stop() marked `stopped` and cancelled the advertising session before
        // taking controlMutex; a registering addService was woken via
        // `signal`, cleans up its own table/app registration and then releases
        // controlMutex.
        controlMutex.lock()

        // Fence in-flight notify() calls. notify() never takes controlMutex,
        // so a callback executing notify() on the BTC task can finish while
        // stop waits here; new notify() calls observe stopped == true under
        // mutex and throw without calling Bluedroid. The fence is released
        // before any GATT unregister/teardown call.
        notificationMutex.lock()
        notificationMutex.unlock()

        mutex.lock()
        let currentState = serviceState
        let serviceTable = table
        let serviceAppID = appID
        let serviceGattsIf = gattsIf
        table = nil
        appID = 0
        gattsIf = 0xFF
        serviceState = .none
        tableReady = false
        registrationErrorCode = nil
        creationQueued = false
        creationFinished = false
        serviceUUID = nil
        characteristics = []
        mutex.unlock()

        var tableToDestroy: OpaquePointer? = nil
        if currentState == .ready {
            tableToDestroy = serviceTable
        } else if let serviceTable {
            // Defensive: never destroy table buffers that addService still
            // owns or that Bluedroid may reference in a non-ready state.
            logger.warning("Leaving GATT attribute table allocated for non-ready service state")
            _ = serviceTable
        }

        if serviceAppID != 0 {
            BluetoothController.unregisterServer(
                appID: serviceAppID,
                pointer: Unmanaged.passUnretained(self).toOpaque()
            )
        }
        if serviceGattsIf != 0xFF {
            let result = esp_ble_gatts_app_unregister(serviceGattsIf)
            if result != EspError.ok.code && result != EspError.invalidState.code {
                logger.warning("Failed to unregister the GATT application (error \(result))")
            }
        }
        if let tableToDestroy {
            shim_ble_gatt_table_destroy(tableToDestroy)
        }
        controlMutex.unlock()
        lease.release()
    }

    deinit {
        stop()
    }

    // MARK: - GATTS event dispatch

    /// Handles one Bluedroid GATTS event for this peripheral.
    ///
    /// Called by ``BluetoothController/dispatchGATTS(event:gattsIf:param:)``
    /// on the BTC task while the peripheral is retained by the caller.
    func handleGATTSEvent(
        event: esp_gatts_cb_event_t,
        gattsIf: esp_gatt_if_t,
        param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?
    ) {
        switch event {
        case ESP_GATTS_REG_EVT:
            handleRegistrationEvent(gattsIf: gattsIf, param: param)
        case ESP_GATTS_CREAT_ATTR_TAB_EVT:
            handleAttributeTableCreated(param: param)
        case ESP_GATTS_WRITE_EVT:
            handleWriteEvent(param: param)
        case ESP_GATTS_EXEC_WRITE_EVT:
            handleExecuteWriteEvent(param: param)
        case ESP_GATTS_CONNECT_EVT:
            handleConnectEvent(param: param)
        case ESP_GATTS_DISCONNECT_EVT:
            handleDisconnectEvent(param: param)
        case ESP_GATTS_READ_EVT:
            handleReadEvent(param: param)
        case ESP_GATTS_CONF_EVT:
            if let param, param.pointee.conf.status != ESP_GATT_OK {
                logger.warning("Notification confirmation failed (status \(param.pointee.conf.status.rawValue))")
            }
        default:
            break
        }
    }

    private func handleRegistrationEvent(
        gattsIf: esp_gatt_if_t,
        param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?
    ) {
        let status = param?.pointee.reg.status ?? ESP_GATT_ERROR
        if status != ESP_GATT_OK {
            let code = Int32(truncatingIfNeeded: status.rawValue)
            mutex.lock()
            let shouldSignal = !stopped && serviceState == .registering
            if shouldSignal {
                tableReady = false
                registrationErrorCode = code == 0 ? EspError.fail.code : code
            }
            mutex.unlock()
            if shouldSignal {
                logger.error("GATT application registration failed (status \(status.rawValue))")
                signal.send()
            }
            return
        }

        mutex.lock()
        guard !stopped, serviceState == .registering, let table else {
            mutex.unlock()
            return
        }
        self.gattsIf = gattsIf
        let registerResult = shim_ble_gatt_table_register(table, gattsIf, 0)
        if registerResult == EspError.ok.code {
            creationQueued = true
            creationFinished = false
        } else {
            tableReady = false
            registrationErrorCode = registerResult == 0 ? EspError.fail.code : registerResult
        }
        mutex.unlock()

        if registerResult != EspError.ok.code {
            logger.error("Failed to create the GATT attribute table (error \(registerResult))")
            signal.send()
        }
    }

    private func handleAttributeTableCreated(
        param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?
    ) {
        mutex.lock()
        let completesCreation = creationQueued && !creationFinished
        if completesCreation {
            creationFinished = true
        }
        if stopped || serviceState != .registering {
            mutex.unlock()
            if completesCreation {
                creationSignal.send()
            }
            return
        }

        var failureCode: Int32? = nil
        if let param {
            let status = param.pointee.add_attr_tab.status
            let handleCount = param.pointee.add_attr_tab.num_handle
            if status == ESP_GATT_OK,
                let handles = param.pointee.add_attr_tab.handles,
                let table,
                shim_ble_gatt_table_record_handles(table, handles, handleCount) == EspError.ok.code {
                let startResult = esp_ble_gatts_start_service(
                    shim_ble_gatt_table_service_handle(table)
                )
                if startResult == EspError.ok.code {
                    for index in 0..<characteristics.count {
                        characteristics[index].valueHandle = shim_ble_gatt_table_value_handle(table, index)
                        characteristics[index].cccdHandle = shim_ble_gatt_table_cccd_handle(table, index)
                    }
                    tableReady = true
                    registrationErrorCode = nil
                } else {
                    failureCode = startResult
                }
            } else if status != ESP_GATT_OK {
                failureCode = Int32(truncatingIfNeeded: status.rawValue)
            } else {
                failureCode = EspError.fail.code
                logger.error("Creating the GATT attribute table failed (status \(status.rawValue), handles \(handleCount))")
            }
        } else {
            failureCode = EspError.fail.code
        }

        if let failureCode {
            tableReady = false
            registrationErrorCode = failureCode == 0 ? EspError.fail.code : failureCode
        }
        mutex.unlock()

        signal.send()
        if completesCreation {
            creationSignal.send()
        }
    }

    private func handleWriteEvent(param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?) {
        guard let param else { return }
        let write = param.pointee.write
        let handle = write.handle
        let connectionID = write.conn_id
        let transactionID = write.trans_id
        let offset = write.offset
        let length = Int(write.len)
        let needResponse = write.need_rsp
        let isPrepared = write.is_prep

        var data: [UInt8] = []
        if let valuePointer = write.value, length > 0 {
            data.reserveCapacity(length)
            for index in 0..<length {
                data.append(valuePointer[index])
            }
        }

        if isPrepared {
            handlePrepareWrite(
                handle: handle,
                connectionID: connectionID,
                transactionID: transactionID,
                offset: offset,
                data: data,
                needResponse: needResponse
            )
            return
        }

        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        let gattsIf = self.gattsIf
        let currentPeer = peer
        var responseStatus = ESP_GATT_OK
        var handler: ((BluetoothPeerIdentifier, [UInt8]) -> Void)? = nil
        var callbackData: [UInt8] = []

        if let index = characteristics.firstIndex(where: {
            $0.valueHandle != 0 && $0.valueHandle == handle && $0.properties.isWritable
        }) {
            if data.count > characteristics[index].maximumValueLength {
                responseStatus = ESP_GATT_INVALID_ATTR_LEN
            } else {
                characteristics[index].currentValue = data
                let uuid = characteristics[index].uuid
                if let box = writeHandlers.first(where: { $0.characteristic == uuid }) {
                    handler = box.handler
                    callbackData = data
                }
            }
        } else if characteristics.contains(where: {
            $0.cccdHandle != 0 && $0.cccdHandle == handle
        }) {
            if data.count != 2 {
                responseStatus = ESP_GATT_INVALID_ATTR_LEN
            }
        } else {
            responseStatus = ESP_GATT_INVALID_HANDLE
        }
        mutex.unlock()

        if let handler, let currentPeer {
            handler(currentPeer, callbackData)
        }
        if needResponse {
            let sendResult = shim_ble_gatts_send_response(
                gattsIf,
                connectionID,
                transactionID,
                responseStatus
            )
            if sendResult != EspError.ok.code {
                logger.warning("Failed to send write response (error \(sendResult))")
            }
        }
    }

    private func handlePrepareWrite(
        handle: UInt16,
        connectionID: UInt16,
        transactionID: UInt32,
        offset: UInt16,
        data: [UInt8],
        needResponse: Bool
    ) {
        mutex.lock()
        var status = ESP_GATT_OK
        if stopped || serviceState != .ready {
            status = ESP_GATT_INVALID_HANDLE
            preparedCharacteristicIndex = nil
            preparedValue = []
            preparedWriteInvalid = false
        } else if let index = characteristics.firstIndex(where: {
            $0.valueHandle != 0 && $0.valueHandle == handle && $0.properties.isWritable
        }) {
            if preparedCharacteristicIndex == nil {
                preparedCharacteristicIndex = index
                preparedValue = []
                preparedWriteInvalid = false
            }
            if preparedCharacteristicIndex != index {
                preparedWriteInvalid = true
            } else if !preparedWriteInvalid {
                let maximumLength = characteristics[index].maximumValueLength
                if Int(offset) != preparedValue.count
                    || Int(offset) + data.count > maximumLength {
                    preparedWriteInvalid = true
                } else {
                    for byte in data {
                        preparedValue.append(byte)
                    }
                }
            }
        } else {
            status = ESP_GATT_INVALID_HANDLE
        }
        let gattsIf = self.gattsIf
        mutex.unlock()

        if needResponse {
            let sendResult = data.withUnsafeBufferPointer { buffer -> esp_err_t in
                shim_ble_gatts_send_value_response(
                    gattsIf,
                    connectionID,
                    transactionID,
                    status,
                    handle,
                    offset,
                    buffer.baseAddress,
                    UInt16(buffer.count)
                )
            }
            if sendResult != EspError.ok.code {
                logger.warning("Failed to send prepare-write response (error \(sendResult))")
            }
        }
    }

    private func handleExecuteWriteEvent(param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?) {
        guard let param else { return }
        let exec = param.pointee.exec_write
        let connectionID = exec.conn_id
        let transactionID = exec.trans_id
        let isExecuteRequest = exec.exec_write_flag == 0x01

        mutex.lock()
        let gattsIf = self.gattsIf
        let currentPeer = peer
        var responseStatus = ESP_GATT_OK
        var handler: ((BluetoothPeerIdentifier, [UInt8]) -> Void)? = nil
        var payload: [UInt8] = []
        if stopped || serviceState != .ready {
            responseStatus = ESP_GATT_INVALID_HANDLE
        } else if isExecuteRequest {
            if preparedWriteInvalid {
                responseStatus = ESP_GATT_INVALID_ATTR_LEN
            } else if let index = preparedCharacteristicIndex,
                index < characteristics.count,
                !preparedValue.isEmpty {
                let uuid = characteristics[index].uuid
                if let box = writeHandlers.first(where: { $0.characteristic == uuid }) {
                    handler = box.handler
                    payload = preparedValue
                }
                characteristics[index].currentValue = preparedValue
            }
        }
        preparedCharacteristicIndex = nil
        preparedValue = []
        preparedWriteInvalid = false
        mutex.unlock()

        if let handler, let currentPeer {
            handler(currentPeer, payload)
        }
        let sendResult = shim_ble_gatts_send_response(
            gattsIf,
            connectionID,
            transactionID,
            responseStatus
        )
        if sendResult != EspError.ok.code {
            logger.warning("Failed to send execute-write response (error \(sendResult))")
        }
    }

    private func handleConnectEvent(param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?) {
        guard let param else { return }
        var address = [UInt8](repeating: 0, count: 6)
        address.withUnsafeMutableBufferPointer { buffer in
            shim_ble_gatts_connect_address(UnsafePointer(param), buffer.baseAddress)
        }
        let connectedPeer = BluetoothPeerIdentifier(uncheckedBytes: address)
        let connectionID = param.pointee.connect.conn_id

        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        self.connectionID = connectionID
        peer = connectedPeer
        preparedCharacteristicIndex = nil
        preparedValue = []
        preparedWriteInvalid = false
        let handler = connectHandler
        let session = advertisingSession
        mutex.unlock()

        session?.handleConnected()
        handler?(connectedPeer)
    }

    private func handleDisconnectEvent(param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?) {
        var address = [UInt8](repeating: 0, count: 6)
        if let param {
            address.withUnsafeMutableBufferPointer { buffer in
                shim_ble_gatts_disconnect_address(UnsafePointer(param), buffer.baseAddress)
            }
        }
        let fallbackPeer = BluetoothPeerIdentifier(uncheckedBytes: address)

        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        let previousPeer = peer ?? fallbackPeer
        connectionID = nil
        peer = nil
        preparedCharacteristicIndex = nil
        preparedValue = []
        preparedWriteInvalid = false
        let handler = disconnectHandler
        let session = advertisingSession
        mutex.unlock()

        handler?(previousPeer)
        mutex.lock()
        let stillStopped = stopped
        let sameSession = advertisingSession === session
        mutex.unlock()
        if !stillStopped && sameSession {
            session?.restartAfterDisconnect()
        }
    }

    private func handleReadEvent(param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?) {
        guard let param, param.pointee.read.need_rsp else { return }
        let read = param.pointee.read
        mutex.lock()
        let gattsIf = self.gattsIf
        var value: [UInt8] = []
        var status = ESP_GATT_INVALID_HANDLE
        if !stopped, serviceState == .ready,
            let index = characteristics.firstIndex(where: {
                $0.valueHandle != 0 && $0.valueHandle == read.handle
            }) {
            value = characteristics[index].currentValue
            status = ESP_GATT_OK
        }
        mutex.unlock()

        let offset = Int(read.offset)
        if status == ESP_GATT_OK {
            if offset > value.count {
                status = ESP_GATT_INVALID_OFFSET
                value = []
            } else if offset > 0 {
                var sliced: [UInt8] = []
                if offset < value.count {
                    for index in offset..<value.count {
                        sliced.append(value[index])
                    }
                }
                value = sliced
            }
        } else {
            value = []
        }
        let sendResult = value.withUnsafeBufferPointer { buffer -> esp_err_t in
            shim_ble_gatts_send_value_response(
                gattsIf,
                read.conn_id,
                read.trans_id,
                status,
                read.handle,
                read.offset,
                buffer.baseAddress,
                UInt16(buffer.count)
            )
        }
        if sendResult != EspError.ok.code {
            logger.warning("Failed to send read response (error \(sendResult))")
        }
    }

    // MARK: - Helpers

    private func validate(_ service: GATTService) -> Bool {
        guard !service.characteristics.isEmpty && service.characteristics.count <= 8 else {
            logger.error("A GATT service must contain 1 to 8 characteristics")
            return false
        }
        var seenUUIDs: [BluetoothUUID] = []
        for characteristic in service.characteristics {
            if seenUUIDs.contains(characteristic.uuid) {
                logger.error("Duplicate GATT characteristic UUID \(characteristic.uuid.uuidString)")
                return false
            }
            seenUUIDs.append(characteristic.uuid)
            if characteristic.properties.isEmpty
                || (characteristic.properties.rawValue & ~GATTCharacteristicProperties.supported.rawValue) != 0 {
                logger.error("Invalid GATT characteristic properties")
                return false
            }
            if characteristic.maximumValueLength < 1 || characteristic.maximumValueLength > 512 {
                logger.error("Invalid GATT characteristic maximum length \(characteristic.maximumValueLength)")
                return false
            }
            if characteristic.initialValue.count > characteristic.maximumValueLength {
                logger.error("GATT characteristic initial value exceeds its maximum length")
                return false
            }
        }
        return true
    }

    private static func permissions(for properties: GATTCharacteristicProperties) -> UInt16 {
        var permissions: UInt16 = 0
        if properties.isReadable {
            permissions |= UInt16(ESP_GATT_PERM_READ)
        }
        if properties.isWritable {
            permissions |= UInt16(ESP_GATT_PERM_WRITE)
        }
        if permissions == 0 {
            // Bluedroid expects a non-zero permission on value attributes;
            // notify/indicate-only characteristics use read like the upstream
            // Bluedroid UART service.
            permissions = UInt16(ESP_GATT_PERM_READ)
        }
        return permissions
    }

    /// Drains both binary signals at the start of a fresh `addService`
    /// attempt. Must be called while holding `controlMutex` (no other
    /// `addService` is active).
    private func drainPendingSignals() {
        while signal.wait(milliseconds: 0) {}
        while creationSignal.wait(milliseconds: 0) {}
    }

    /// Waits for the current GATT registration attempt to reach a terminal
    /// state (stopped, failed, or ready), ignoring stale signal grants.
    private func waitForServiceRegistration(timeoutMilliseconds: Int) -> Bool {
        var remaining = timeoutMilliseconds
        while true {
            mutex.lock()
            let stoppedNow = stopped
            let errorNow = registrationErrorCode
            let readyNow = tableReady
            mutex.unlock()
            if stoppedNow || errorNow != nil || readyNow {
                return true
            }
            if remaining <= 0 {
                return false
            }
            let slice = remaining < 500 ? remaining : 500
            let signalled = signal.wait(milliseconds: UInt32(slice))
            if !signalled {
                remaining -= slice
            }
        }
    }

    /// Waits until attribute-table creation for the current attempt has
    /// finished (or was never queued), looping across stale signal grants.
    /// Returns false only after the timeout elapses without completion.
    private func waitForCreationCompletion(timeoutMilliseconds: Int) -> Bool {
        var remaining = timeoutMilliseconds
        while true {
            mutex.lock()
            let queued = creationQueued
            let finished = creationFinished
            mutex.unlock()
            if !queued || finished {
                return true
            }
            if remaining <= 0 {
                return false
            }
            let slice = remaining < 500 ? remaining : 500
            let signalled = creationSignal.wait(milliseconds: UInt32(slice))
            if !signalled {
                remaining -= slice
            }
        }
    }

    private func abandonPreparingService() {
        mutex.lock()
        if serviceState == .preparing {
            serviceState = .none
        }
        mutex.unlock()
    }

    /// Cleans up a failed or cancelled `addService` registration.
    ///
    /// The calling `addService` task holds `controlMutex` and is the only
    /// owner that may destroy the published table in `.registering` /
    /// `.cancelling`; `stop()` waits on `controlMutex` before touching shared
    /// state. If Bluedroid has an attribute-table creation in flight, keep the
    /// controller registry entry active and wait (bounded) for the
    /// `CREAT_ATTR_TAB_EVT` completion before unregistering and freeing the
    /// table buffers. On an abnormal timeout the buffers are intentionally
    /// left allocated rather than freed while Bluedroid might still read them.
    private func cleanupRegisteringService(table expectedTable: OpaquePointer, appID: UInt16) {
        mutex.lock()
        if serviceState == .registering {
            serviceState = .cancelling
        }
        let mustWaitForCreation = creationQueued && !creationFinished
        mutex.unlock()

        var creationTimedOut = false
        if mustWaitForCreation {
            // Stale grants are ignored: waitForCreationCompletion re-checks
            // creationFinished under `mutex` and only returns true when the
            // table creation is complete (or was never queued). If it times
            // out, the table buffers are leaked rather than freed while
            // Bluedroid may still reference them.
            let creationCompleted = waitForCreationCompletion(timeoutMilliseconds: 2000)
            if !creationCompleted {
                creationTimedOut = true
                logger.error("Timed out waiting for GATT attribute table creation; leaving table buffers allocated")
            }
        }

        mutex.lock()
        let tableOwned = table == expectedTable ? table : nil
        let finalGattsIf = gattsIf
        if serviceState == .registering || serviceState == .cancelling {
            table = nil
            self.appID = 0
            gattsIf = 0xFF
            serviceState = .none
            tableReady = false
            registrationErrorCode = nil
            creationQueued = false
            creationFinished = false
            serviceUUID = nil
            characteristics = []
        }
        mutex.unlock()

        BluetoothController.unregisterServer(
            appID: appID,
            pointer: Unmanaged.passUnretained(self).toOpaque()
        )
        if finalGattsIf != 0xFF {
            let result = esp_ble_gatts_app_unregister(finalGattsIf)
            if result != EspError.ok.code && result != EspError.invalidState.code {
                logger.warning("Failed to unregister the GATT application (error \(result))")
            }
        }
        if let tableOwned, !creationTimedOut {
            shim_ble_gatt_table_destroy(tableOwned)
        }
    }
}
