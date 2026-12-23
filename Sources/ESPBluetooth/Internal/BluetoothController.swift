import CESPBluetooth
import ESPCore
import ESPStorage

/// One registered GATT server application. The pointer is an unretained
/// reference to the ``BluetoothPeripheral`` that registered it; it is cleared
/// by the peripheral's `stop()` or by controller teardown before the
/// peripheral can be deallocated.
final class GATTServerRegistration {
    let appID: UInt16
    var gattsIf: UInt8
    let pointer: UnsafeMutableRawPointer

    init(appID: UInt16, pointer: UnsafeMutableRawPointer) {
        self.appID = appID
        self.gattsIf = 0xFF
        self.pointer = pointer
    }
}

/// Mutable state shared by every `ESPBluetooth` owner and the Bluedroid
/// callbacks.
///
/// Locking design:
/// - `lifecycleMutex` serializes controller `acquire()`/`release()`,
///   initialization, rollback and teardown. It is never taken by Bluedroid
///   trampolines, so blocking ESP-IDF/Bluedroid/controller/NVS calls made
///   while holding it cannot deadlock against a BTC-task callback.
/// - `registryMutex` guards the callback registries and `isTearingDown`. It is
///   held only for short lookups/insertions (never across an ESP-IDF call that
///   can block or across user callbacks), so trampolines that need it always
///   make progress while teardown is waiting for BTC events.
/// - Lock order is `lifecycleMutex` -> `registryMutex`. Trampolines take only
///   `registryMutex`, retain the callback target, release the lock, and then
///   invoke the peripheral/session handler without holding it.
final class BluetoothRuntimeState: @unchecked Sendable {
    let lifecycleMutex = ESP.Mutex()
    let registryMutex = ESP.Mutex()

    // Shared controller lease and lifecycle flags (lifecycleMutex only).
    var leaseCount = 0
    var nvsInitialized = false
    var controllerInitialized = false
    var controllerEnabled = false
    var bluedroidInitialized = false
    var bluedroidEnabled = false
    var callbacksRegistered = false

    // Registry state (registryMutex only).
    var isTearingDown = false
    var nextApplicationID: UInt16 = 1
    var servers: [GATTServerRegistration] = []
    var advertisingSessionPointer: UnsafeMutableRawPointer?
    var extendedAdvertisingSessionPointer: UnsafeMutableRawPointer?
}

/// Process-wide owner of the ESP-IDF Bluetooth controller and Bluedroid host.
///
/// The controller and Bluedroid are singletons in ESP-IDF, so the SDK
/// initializes them once on the first lease and tears them down in reverse
/// order when the last lease is released. Every acquisition is paired with
/// exactly one release through ``BluetoothControllerLease``.
enum BluetoothController {
    static let state = BluetoothRuntimeState()

    /// Acquires a lease on the shared Bluetooth controller, starting the
    /// controller and Bluedroid host if this is the first lease.
    ///
    /// Runs under `lifecycleMutex`; blocking initialization/rollback calls are
    /// made without holding `registryMutex`, so Bluedroid callbacks cannot
    /// block teardown or acquisition.
    ///
    /// - Returns: A lease that must be released exactly once.
    /// - Throws: `EspError` if NVS, the controller, Bluedroid or callback
    ///   registration fails; partially acquired resources are released before
    ///   throwing.
    static func acquire() throws(EspError) -> BluetoothControllerLease {
        state.lifecycleMutex.lock()
        defer { state.lifecycleMutex.unlock() }

        if state.leaseCount > 0 {
            state.leaseCount += 1
            return BluetoothControllerLease()
        }

        if hasResources {
            if let teardownError = teardownStack() {
                Logger(label: "ESPBluetooth").error("Bluetooth cleanup did not complete")
                throw teardownError
            }
        }

        do {
            try initializeStack()
        } catch {
            let initializationError = error
            if teardownStack() != nil {
                Logger(label: "ESPBluetooth").warning(
                    "Bluetooth rollback did not complete; will retry on the next acquire"
                )
            }
            throw initializationError
        }

        state.leaseCount = 1
        return BluetoothControllerLease()
    }

    /// Releases one lease, stopping and deinitializing the shared controller
    /// when no lease remains.
    ///
    /// Runs under `lifecycleMutex` only. `teardownStack()` marks the runtime as
    /// tearing down and clears callback registrations under a short
    /// `registryMutex` critical section, then performs the blocking Bluedroid
    /// and controller teardown without `registryMutex`, so BTC-task
    /// trampolines can always complete and Bluedroid's disable/deinit can
    /// finish.
    fileprivate static func release() {
        state.lifecycleMutex.lock()
        defer { state.lifecycleMutex.unlock() }

        guard state.leaseCount > 0 else { return }
        state.leaseCount -= 1
        guard state.leaseCount == 0 else { return }

        if teardownStack() != nil {
            Logger(label: "ESPBluetooth").warning(
                "Bluetooth teardown did not complete; will retry on the next acquire"
            )
        }
    }

    private static var hasResources: Bool {
        state.nvsInitialized
            || state.controllerInitialized
            || state.controllerEnabled
            || state.bluedroidInitialized
            || state.bluedroidEnabled
            || state.callbacksRegistered
    }

    private static func initializeStack() throws(EspError) {
        let logger = Logger(label: "ESPBluetooth")

        state.registryMutex.lock()
        state.isTearingDown = false
        state.servers.removeAll()
        state.advertisingSessionPointer = nil
        state.extendedAdvertisingSessionPointer = nil
        state.registryMutex.unlock()

        do {
            try Nvs.initialize()
        } catch {
            logger.error("Failed to initialize NVS (error \(error.code))")
            throw error
        }
        state.nvsInitialized = true

        var controllerConfig = shim_bt_controller_init_config_default()
        let controllerInitResult = esp_bt_controller_init(&controllerConfig)
        guard controllerInitResult == EspError.ok.code else {
            logger.error("Failed to initialize the Bluetooth controller (error \(controllerInitResult))")
            throw EspError(code: controllerInitResult)
        }
        state.controllerInitialized = true

        let enableResult = esp_bt_controller_enable(ESP_BT_MODE_BLE)
        guard enableResult == EspError.ok.code else {
            logger.error("Failed to enable the Bluetooth controller (error \(enableResult))")
            throw EspError(code: enableResult)
        }
        state.controllerEnabled = true

        let bluedroidInitResult = esp_bluedroid_init()
        guard bluedroidInitResult == EspError.ok.code else {
            logger.error("Failed to initialize Bluedroid (error \(bluedroidInitResult))")
            throw EspError(code: bluedroidInitResult)
        }
        state.bluedroidInitialized = true

        let bluedroidEnableResult = esp_bluedroid_enable()
        guard bluedroidEnableResult == EspError.ok.code else {
            logger.error("Failed to enable Bluedroid (error \(bluedroidEnableResult))")
            throw EspError(code: bluedroidEnableResult)
        }
        state.bluedroidEnabled = true

        let gattsRegisterResult = esp_ble_gatts_register_callback(bluetoothGATTSHandler)
        guard gattsRegisterResult == EspError.ok.code else {
            logger.error("Failed to register the GATTS callback (error \(gattsRegisterResult))")
            throw EspError(code: gattsRegisterResult)
        }

        let gapRegisterResult = esp_ble_gap_register_callback(bluetoothGAPHandler)
        guard gapRegisterResult == EspError.ok.code else {
            logger.error("Failed to register the GAP callback (error \(gapRegisterResult))")
            throw EspError(code: gapRegisterResult)
        }
        state.callbacksRegistered = true

        let mtuResult = esp_ble_gatt_set_local_mtu(512)
        if mtuResult != EspError.ok.code {
            logger.warning("Failed to set preferred GATT MTU to 512 (error \(mtuResult))")
        }
    }

    /// Stops and releases the shared controller stack in reverse
    /// initialization order.
    ///
    /// Must be called with `lifecycleMutex` held (and without
    /// `registryMutex`). Marks the runtime as tearing down and clears the
    /// callback registries under `registryMutex`, releases that short lock,
    /// and only then performs the blocking Bluedroid/controller/NVS calls. Any
    /// callback that arrives during teardown takes `registryMutex` briefly,
    /// sees `isTearingDown` (or an empty registry), and returns without
    /// dispatching to a peripheral or taking any lock held across the blocking
    /// teardown.
    ///
    /// Returns the error that stopped the teardown, leaving the remaining
    /// resources recorded so a later call can retry, or `nil` when everything
    /// was released.
    private static func teardownStack() -> EspError? {
        let logger = Logger(label: "ESPBluetooth")

        state.registryMutex.lock()
        state.isTearingDown = true
        state.servers.removeAll()
        state.advertisingSessionPointer = nil
        state.extendedAdvertisingSessionPointer = nil
        state.registryMutex.unlock()
        defer {
            state.registryMutex.lock()
            state.isTearingDown = false
            state.registryMutex.unlock()
        }

        if state.bluedroidEnabled {
            let result = esp_bluedroid_disable()
            guard result == EspError.ok.code else {
                logger.warning("Failed to disable Bluedroid (error \(result))")
                return EspError(code: result)
            }
            state.bluedroidEnabled = false
        }

        if state.callbacksRegistered {
            state.callbacksRegistered = false
        }

        if state.bluedroidInitialized {
            let result = esp_bluedroid_deinit()
            guard result == EspError.ok.code else {
                logger.warning("Failed to deinitialize Bluedroid (error \(result))")
                return EspError(code: result)
            }
            state.bluedroidInitialized = false
        }

        if state.controllerEnabled {
            let result = esp_bt_controller_disable()
            guard result == EspError.ok.code else {
                logger.warning("Failed to disable the Bluetooth controller (error \(result))")
                return EspError(code: result)
            }
            state.controllerEnabled = false
        }

        if state.controllerInitialized {
            let result = esp_bt_controller_deinit()
            guard result == EspError.ok.code else {
                logger.warning("Failed to deinitialize the Bluetooth controller (error \(result))")
                return EspError(code: result)
            }
            state.controllerInitialized = false
        }

        if state.nvsInitialized {
            do {
                try Nvs.deinitialize()
                state.nvsInitialized = false
            } catch {
                logger.warning("Failed to deinitialize NVS (error \(error.code))")
                return error
            }
        }

        return nil
    }

    /// Sets the GAP device name used by subsequent advertisements.
    ///
    /// - Parameter name: The device name (1 to 26 UTF-8 bytes).
    /// - Throws: `EspError` if Bluedroid rejects the name.
    static func setDeviceName(_ name: String) throws(EspError) {
        let bytes = Array(name.utf8)
        let result = bytes.withUnsafeBufferPointer { buffer -> esp_err_t in
            shim_ble_set_device_name_bytes(buffer.baseAddress, buffer.count)
        }
        guard result == EspError.ok.code else {
            Logger(label: "ESPBluetooth").error("Failed to set device name (error \(result))")
            throw EspError(code: result)
        }
    }

    // MARK: - GATT server registry

    /// Allocates a Bluedroid application id in `1...ESP_APP_ID_MAX` and
    /// registers an unretained peripheral pointer.
    ///
    /// Returns `nil` when the controller is tearing down or all valid
    /// application ids are in use. Never wraps into `0xFFFF`.
    static func registerServer(pointer: UnsafeMutableRawPointer) -> UInt16? {
        state.registryMutex.lock()
        defer { state.registryMutex.unlock() }
        if state.isTearingDown {
            return nil
        }
        let maximumApplicationID = UInt16(ESP_APP_ID_MAX)
        var appID = state.nextApplicationID
        if appID < 1 || appID > maximumApplicationID {
            appID = 1
        }
        var attempts: UInt16 = 0
        while state.servers.contains(where: { $0.appID == appID }) {
            appID = appID == maximumApplicationID ? 1 : appID + 1
            attempts += 1
            if attempts >= maximumApplicationID {
                Logger(label: "ESPBluetooth").error("No free GATT application ids")
                return nil
            }
        }
        state.nextApplicationID = appID == maximumApplicationID ? 1 : appID + 1
        state.servers.append(GATTServerRegistration(appID: appID, pointer: pointer))
        return appID
    }

    static func unregisterServer(appID: UInt16, pointer: UnsafeMutableRawPointer) {
        state.registryMutex.lock()
        defer { state.registryMutex.unlock() }
        if let index = state.servers.firstIndex(where: {
            $0.appID == appID && $0.pointer == pointer
        }) {
            state.servers.remove(at: index)
        }
    }

    // MARK: - Advertising session registry

    static func registerAdvertisingSession(pointer: UnsafeMutableRawPointer) throws(EspError) {
        state.registryMutex.lock()
        defer { state.registryMutex.unlock() }
        guard !state.isTearingDown, state.advertisingSessionPointer == nil else {
            Logger(label: "ESPBluetooth").error("Another advertisement is already active")
            throw EspError.invalidState
        }
        state.advertisingSessionPointer = pointer
    }

    static func unregisterAdvertisingSession(pointer: UnsafeMutableRawPointer) {
        state.registryMutex.lock()
        defer { state.registryMutex.unlock() }
        if state.advertisingSessionPointer == pointer {
            state.advertisingSessionPointer = nil
        }
    }

    static func registerExtendedAdvertisingSession(
        pointer: UnsafeMutableRawPointer
    ) throws(EspError) {
        state.registryMutex.lock()
        defer { state.registryMutex.unlock() }
        guard !state.isTearingDown, state.extendedAdvertisingSessionPointer == nil else {
            Logger(label: "ESPBluetooth").error(
                "Another extended advertisement is already active"
            )
            throw EspError.invalidState
        }
        state.extendedAdvertisingSessionPointer = pointer
    }

    static func unregisterExtendedAdvertisingSession(pointer: UnsafeMutableRawPointer) {
        state.registryMutex.lock()
        defer { state.registryMutex.unlock() }
        if state.extendedAdvertisingSessionPointer == pointer {
            state.extendedAdvertisingSessionPointer = nil
        }
    }

    // MARK: - Bluedroid callback dispatch

    /// Routes a GATTS event to the registered peripheral that owns the
    /// GATT interface (or application id, for the registration event).
    ///
    /// `registryMutex` is held only while checking `isTearingDown`, looking
    /// up and retaining the target. It is released before the peripheral
    /// handler runs (which may lock the peripheral's state mutex and invoke
    /// user closures).
    static func dispatchGATTS(
        event: esp_gatts_cb_event_t,
        gattsIf: esp_gatt_if_t,
        param: UnsafeMutablePointer<esp_ble_gatts_cb_param_t>?
    ) {
        state.registryMutex.lock()
        if state.isTearingDown {
            state.registryMutex.unlock()
            return
        }
        var target: BluetoothPeripheral? = nil
        if event == ESP_GATTS_REG_EVT, let param {
            let appID = param.pointee.reg.app_id
            if let index = state.servers.firstIndex(where: { $0.appID == appID }) {
                let registration = state.servers[index]
                if param.pointee.reg.status == ESP_GATT_OK {
                    registration.gattsIf = gattsIf
                }
                target = Unmanaged<BluetoothPeripheral>
                    .fromOpaque(registration.pointer)
                    .takeUnretainedValue()
            }
        } else if let registration = state.servers.first(where: {
            $0.gattsIf != 0xFF && $0.gattsIf == gattsIf
        }) {
            target = Unmanaged<BluetoothPeripheral>
                .fromOpaque(registration.pointer)
                .takeUnretainedValue()
        }
        state.registryMutex.unlock()

        target?.handleGATTSEvent(event: event, gattsIf: gattsIf, param: param)
    }

    /// Routes a GAP event to the active advertising sessions, if any.
    ///
    /// As with `dispatchGATTS`, `registryMutex` is released before the session
    /// handlers run. Both the legacy and extended advertising sessions (at
    /// most one of each can be registered) receive the event; each ignores
    /// events it does not handle.
    static func dispatchGAP(
        event: esp_gap_ble_cb_event_t,
        param: UnsafeMutablePointer<esp_ble_gap_cb_param_t>?
    ) {
        state.registryMutex.lock()
        if state.isTearingDown {
            state.registryMutex.unlock()
            return
        }
        var session: BluetoothAdvertisingSession? = nil
        if let pointer = state.advertisingSessionPointer {
            session = Unmanaged<BluetoothAdvertisingSession>
                .fromOpaque(pointer)
                .takeUnretainedValue()
        }
        var extendedSession: BluetoothExtendedAdvertisingSession? = nil
        if let pointer = state.extendedAdvertisingSessionPointer {
            extendedSession = Unmanaged<BluetoothExtendedAdvertisingSession>
                .fromOpaque(pointer)
                .takeUnretainedValue()
        }
        state.registryMutex.unlock()

        session?.handleGAPEvent(event: event, param: param)
        extendedSession?.handleGAPEvent(event: event, param: param)
    }
}

/// A reference-counted lease on the shared Bluetooth controller.
///
/// Release it explicitly with ``release()`` when done; `deinit` releases it if
/// the owner forgot. Calling ``release()`` more than once has no further
/// effect, so the shared controller is never torn down twice by one lease.
final class BluetoothControllerLease {
    private var isReleased = false

    fileprivate init() {}

    /// Releases this lease. The last release stops and deinitializes the
    /// shared Bluetooth controller and Bluedroid host.
    func release() {
        guard !isReleased else { return }
        isReleased = true
        BluetoothController.release()
    }

    deinit {
        release()
    }
}
