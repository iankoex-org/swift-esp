import CESPWiFi
import ESPCore
import ESPStorage

/// Mutable state of the process-wide Wi-Fi driver, guarded by
/// `WirelessDriver.mutex`.
private final class WirelessDriverState: @unchecked Sendable {
    var leaseCount = 0
    var nvsInitialized = false
    var stationNetif: OpaquePointer?
    var accessPointNetif: OpaquePointer?
    var accessPointStarted = false
    var ownsEventLoop = false
    var driverInitialized = false
    var driverStarted = false
    let scanMutex = ESP.Mutex()
}

/// The Wi-Fi interface an owner of the shared driver needs.
enum WirelessInterfaceRole: Equatable {
    /// Station interface, created and started on the first lease.
    case station
    /// Software access-point interface; started later by ``WirelessHotspot``
    /// after its access-point configuration has been applied.
    case accessPoint
}

/// Process-wide owner of the ESP-IDF Wi-Fi driver stack.
///
/// The Wi-Fi driver, default event loop and default station network interface
/// are singletons in ESP-IDF, so the SDK initializes them once on the first
/// lease and tears them down in reverse order when the last lease is released.
/// Every acquisition is paired with exactly one release through
/// ``WirelessDriverLease``.
enum WirelessDriver {
    private static let mutex = ESP.Mutex()
    private static let state = WirelessDriverState()

    /// Acquires a lease on the shared Wi-Fi driver stack, initializing it if
    /// this is the first lease.
    ///
    /// All mode transitions are serialized with scans: every driver operation
    /// takes `scanMutex` before `mutex`, and a scan holds both for the duration
    /// of the scan.
    ///
    /// - Parameter interface: The interface role this owner needs. A station
    ///   lease starts the driver immediately. An access-point lease creates
    ///   the access-point network interface without changing the Wi-Fi mode or
    ///   enabling the access point; the access point becomes active only when
    ///   ``startAccessPoint(...)`` applies its configuration and starts the
    ///   driver.
    /// - Returns: A lease that must be released exactly once.
    /// - Throws: `EspError` (typed throws) if any initialization step fails;
    ///   partially acquired resources (including NVS) are released before
    ///   throwing. Throws `EspError.invalidState` if a second software access
    ///   point is requested while one is already active.
    static func acquire(
        interface: WirelessInterfaceRole = .station
    ) throws(EspError) -> WirelessDriverLease {
        state.scanMutex.lock()
        defer { state.scanMutex.unlock() }
        mutex.lock()
        defer { mutex.unlock() }

        if state.leaseCount > 0 {
            try attachInterface(interface)
            state.leaseCount += 1
            return WirelessDriverLease(role: interface)
        }

        // A previous teardown may have stopped partway through on a driver
        // error. Retry it before starting the stack again.
        if hasResources {
            if let teardownError = teardownStack() {
                Logger(label: "ESPWiFi").error("Wi-Fi driver cleanup did not complete")
                throw teardownError
            }
        }

        do {
            try initializeStack(interface: interface)
        } catch {
            let initializationError = error
            if teardownStack() != nil {
                Logger(label: "ESPWiFi").warning(
                    "Wi-Fi driver rollback did not complete; will retry on the next scan"
                )
            }
            throw initializationError
        }

        state.leaseCount = 1
        return WirelessDriverLease(role: interface)
    }

    /// Releases one lease. The released role's resources (access-point mode
    /// and netif, or station netif) are detached before the shared stack is
    /// torn down when the last lease is released.
    fileprivate static func release(interface: WirelessInterfaceRole) {
        state.scanMutex.lock()
        defer { state.scanMutex.unlock() }
        mutex.lock()
        defer { mutex.unlock() }

        guard state.leaseCount > 0 else { return }
        state.leaseCount -= 1

        switch interface {
        case .accessPoint:
            detachAccessPointLocked()
        case .station:
            detachStationLocked()
        }

        guard state.leaseCount == 0 else { return }

        if teardownStack() != nil {
            Logger(label: "ESPWiFi").warning(
                "Wi-Fi driver teardown did not complete; will retry on the next scan"
            )
        }
    }

    /// Scans for access points while the caller holds a driver lease.
    ///
    /// Calls are serialized with each other and with driver mode changes:
    /// `scanMutex` is held for the whole scan so a hotspot start/stop or role
    /// attach/detach cannot change the Wi-Fi mode mid-scan.
    static func scanAccessPoints() throws(EspError) -> [WirelessAccessPoint] {
        let logger = Logger(label: "ESPWiFi")
        state.scanMutex.lock()
        defer { state.scanMutex.unlock() }
        mutex.lock()
        defer { mutex.unlock() }

        let scanResult = esp_wifi_scan_start(nil, true)
        guard scanResult == EspError.ok.code else {
            logger.error("Wi-Fi scan failed (error \(scanResult))")
            throw EspError(code: scanResult)
        }

        var totalCount: UInt16 = 0
        let countResult = esp_wifi_scan_get_ap_num(&totalCount)
        guard countResult == EspError.ok.code else {
            logger.error("Failed to read scanned access point count (error \(countResult))")
            _ = esp_wifi_clear_ap_list()
            throw EspError(code: countResult)
        }
        guard totalCount > 0 else {
            // Free any driver-side AP list even when no records were reported.
            _ = esp_wifi_clear_ap_list()
            return []
        }

        var capacity = totalCount
        var records = [wifi_ap_record_t](
            repeating: wifi_ap_record_t(),
            count: Int(totalCount)
        )
        let recordsResult = records.withUnsafeMutableBufferPointer { buffer in
            esp_wifi_scan_get_ap_records(&capacity, buffer.baseAddress)
        }
        guard recordsResult == EspError.ok.code else {
            logger.error("Failed to read scanned access point records (error \(recordsResult))")
            _ = esp_wifi_clear_ap_list()
            throw EspError(code: recordsResult)
        }

        let heldCount = min(Int(capacity), Int(totalCount))
        var accessPoints: [WirelessAccessPoint] = []
        accessPoints.reserveCapacity(heldCount)
        for index in 0..<heldCount {
            accessPoints.append(makeAccessPoint(from: records[index]))
        }
        return accessPoints
    }

    // MARK: - Driver stack lifecycle

    private static var hasResources: Bool {
        state.nvsInitialized
            || state.driverStarted
            || state.driverInitialized
            || state.accessPointStarted
            || state.stationNetif != nil
            || state.accessPointNetif != nil
            || state.ownsEventLoop
    }

    private static func initializeStack(interface: WirelessInterfaceRole) throws(EspError) {
        let logger = Logger(label: "ESPWiFi")

        do {
            try Nvs.initialize()
        } catch {
            logger.error("Failed to initialize NVS (error \(error.code))")
            throw error
        }
        state.nvsInitialized = true

        let netifInitResult = esp_netif_init()
        guard netifInitResult == EspError.ok.code else {
            logger.error("Failed to initialize the network interface (error \(netifInitResult))")
            throw EspError(code: netifInitResult)
        }

        let loopResult = esp_event_loop_create_default()
        if loopResult == EspError.ok.code {
            state.ownsEventLoop = true
        } else if loopResult != EspError.invalidState.code {
            logger.error("Failed to create the default event loop (error \(loopResult))")
            throw EspError(code: loopResult)
        }

        switch interface {
        case .station:
            guard let netif = esp_netif_create_default_wifi_sta() else {
                logger.error("Failed to create the default Wi-Fi station interface")
                throw EspError(code: EspError.noMem.code)
            }
            state.stationNetif = netif
        case .accessPoint:
            guard let netif = esp_netif_create_default_wifi_ap() else {
                logger.error("Failed to create the default Wi-Fi access point interface")
                throw EspError(code: EspError.noMem.code)
            }
            state.accessPointNetif = netif
        }

        var config = shim_wifi_init_config_default()
        let initResult = esp_wifi_init(&config)
        guard initResult == EspError.ok.code else {
            logger.error("Failed to initialize the Wi-Fi driver (error \(initResult))")
            throw EspError(code: initResult)
        }
        state.driverInitialized = true

        // A station-only stack is ready to scan or connect immediately. An
        // access-point stack leaves the driver stopped and its operating mode
        // untouched here; startAccessPoint switches to AP/APSTA only after it
        // has stopped any running driver and applied the AP configuration.
        if interface == .station {
            let modeResult = esp_wifi_set_mode(WIFI_MODE_STA)
            guard modeResult == EspError.ok.code else {
                logger.error("Failed to set Wi-Fi mode (error \(modeResult))")
                throw EspError(code: modeResult)
            }
            let startResult = esp_wifi_start()
            guard startResult == EspError.ok.code else {
                logger.error("Failed to start the Wi-Fi driver (error \(startResult))")
                throw EspError(code: startResult)
            }
            state.driverStarted = true
        }
    }

    /// Adds an interface role to an already initialized driver stack.
    ///
    /// Attaching the access-point role only creates its network interface: it
    /// never changes the Wi-Fi mode or starts the driver, so an access point
    /// cannot become active before ``startAccessPoint(...)`` applies its
    /// configuration.
    private static func attachInterface(_ interface: WirelessInterfaceRole) throws(EspError) {
        let logger = Logger(label: "ESPWiFi")

        switch interface {
        case .station:
            let createdNetif = state.stationNetif == nil
            if createdNetif {
                guard let netif = esp_netif_create_default_wifi_sta() else {
                    logger.error("Failed to create the default Wi-Fi station interface")
                    throw EspError(code: EspError.noMem.code)
                }
                state.stationNetif = netif
            }
            let rollbackNetif = {
                if createdNetif, let netif = state.stationNetif {
                    esp_netif_destroy_default_wifi(UnsafeMutableRawPointer(netif))
                    state.stationNetif = nil
                }
            }

            if state.driverStarted {
                if state.accessPointStarted {
                    // A configured and running AP owns the driver; add the
                    // station interface without touching the AP role.
                    let modeResult = esp_wifi_set_mode(WIFI_MODE_APSTA)
                    guard modeResult == EspError.ok.code else {
                        rollbackNetif()
                        logger.error("Failed to set Wi-Fi station mode (error \(modeResult))")
                        throw EspError(code: modeResult)
                    }
                }
            } else {
                let mode = state.accessPointStarted ? WIFI_MODE_APSTA : WIFI_MODE_STA
                let modeResult = esp_wifi_set_mode(mode)
                guard modeResult == EspError.ok.code else {
                    rollbackNetif()
                    logger.error("Failed to set Wi-Fi station mode (error \(modeResult))")
                    throw EspError(code: modeResult)
                }
                let startResult = esp_wifi_start()
                guard startResult == EspError.ok.code else {
                    rollbackNetif()
                    logger.error("Failed to start the Wi-Fi driver (error \(startResult))")
                    throw EspError(code: startResult)
                }
                state.driverStarted = true
            }
        case .accessPoint:
            guard state.accessPointNetif == nil else {
                logger.error("A Wi-Fi access point is already active on the shared driver")
                throw EspError.invalidState
            }
            guard let netif = esp_netif_create_default_wifi_ap() else {
                logger.error("Failed to create the default Wi-Fi access point interface")
                throw EspError(code: EspError.noMem.code)
            }
            state.accessPointNetif = netif
        }
    }

    /// Applies the access-point configuration and starts the driver if it is
    /// not already running. Runs while the caller holds an access-point lease
    /// and its event handler is already registered.
    ///
    /// If another role has the driver running (for example a station scan or
    /// network), the driver is stopped first: switching mode on a running
    /// driver would enable the softAP immediately with stale/default
    /// configuration. While stopped, the SDK switches to AP/APSTA mode, applies
    /// the configuration, and only then starts the driver, so the access point
    /// never advertises an unconfigured network.
    static func startAccessPoint(
        ssid: [UInt8],
        password: [UInt8],
        channel: UInt8,
        maximumClients: UInt8,
        isHidden: Bool,
        security: WirelessHotspotSecurity
    ) throws(EspError) {
        state.scanMutex.lock()
        defer { state.scanMutex.unlock() }
        mutex.lock()
        defer { mutex.unlock() }

        let logger = Logger(label: "ESPWiFi")
        guard state.leaseCount > 0, state.accessPointNetif != nil else {
            logger.error("Wi-Fi access point is not available")
            throw EspError.invalidState
        }
        if state.accessPointStarted {
            return
        }

        let authMode: wifi_auth_mode_t
        switch security {
        case .open: authMode = WIFI_AUTH_OPEN
        case .wpa2Personal: authMode = WIFI_AUTH_WPA2_PSK
        case .wpa3Personal: authMode = WIFI_AUTH_WPA3_PSK
        case .wpa2OrWpa3Personal: authMode = WIFI_AUTH_WPA2_WPA3_PSK
        }

        let stationAttached = state.stationNetif != nil
        let targetMode: wifi_mode_t = stationAttached ? WIFI_MODE_APSTA : WIFI_MODE_AP
        let wasStarted = state.driverStarted
        if wasStarted {
            let stopResult = esp_wifi_stop()
            guard stopResult == EspError.ok.code else {
                logger.error(
                    "Failed to stop the Wi-Fi driver before starting the access point (error \(stopResult))"
                )
                throw EspError(code: stopResult)
            }
            state.driverStarted = false
        }

        // esp_wifi_set_config requires the AP interface to be part of the
        // current mode; the driver is stopped here, so the mode switch cannot
        // enable or advertise the access point yet.
        let modeResult = esp_wifi_set_mode(targetMode)
        guard modeResult == EspError.ok.code else {
            restoreAfterFailedAccessPointStart(
                wasStarted: wasStarted,
                stationAttached: stationAttached
            )
            logger.error("Failed to set Wi-Fi access point mode (error \(modeResult))")
            throw EspError(code: modeResult)
        }

        let configResult = ssid.withUnsafeBufferPointer { ssidBuffer in
            password.withUnsafeBufferPointer { passwordBuffer in
                shim_wifi_set_ap_config(
                    ssidBuffer.baseAddress,
                    UInt8(ssidBuffer.count),
                    passwordBuffer.baseAddress,
                    UInt8(passwordBuffer.count),
                    channel,
                    maximumClients,
                    isHidden,
                    Int32(authMode.rawValue),
                    true
                )
            }
        }
        guard configResult == EspError.ok.code else {
            restoreAfterFailedAccessPointStart(
                wasStarted: wasStarted,
                stationAttached: stationAttached
            )
            logger.error("Failed to configure the Wi-Fi access point (error \(configResult))")
            throw EspError(code: configResult)
        }

        let startResult = esp_wifi_start()
        guard startResult == EspError.ok.code else {
            restoreAfterFailedAccessPointStart(
                wasStarted: wasStarted,
                stationAttached: stationAttached
            )
            logger.error("Failed to start the Wi-Fi driver (error \(startResult))")
            throw EspError(code: startResult)
        }
        state.driverStarted = true
        state.accessPointStarted = true
    }

    /// Restores the driver to its pre-start state after a failed
    /// ``startAccessPoint(...)`` attempt.
    private static func restoreAfterFailedAccessPointStart(
        wasStarted: Bool,
        stationAttached: Bool
    ) {
        let logger = Logger(label: "ESPWiFi")
        state.accessPointStarted = false
        if wasStarted {
            _ = esp_wifi_stop()
            state.driverStarted = false
            let restoreMode = esp_wifi_set_mode(stationAttached ? WIFI_MODE_STA : WIFI_MODE_NULL)
            guard restoreMode == EspError.ok.code else {
                logger.warning(
                    "Failed to restore Wi-Fi mode after access point start failure (error \(restoreMode))"
                )
                return
            }
            let restart = esp_wifi_start()
            if restart == EspError.ok.code {
                state.driverStarted = true
            } else {
                logger.warning(
                    "Failed to restore the running Wi-Fi driver after access point start failure (error \(restart))"
                )
            }
        } else {
            // The driver was not running before the attempt; clear AP mode so
            // no unconfigured access point can be started later.
            let clearMode = esp_wifi_set_mode(stationAttached ? WIFI_MODE_STA : WIFI_MODE_NULL)
            if clearMode != EspError.ok.code {
                logger.warning(
                    "Failed to clear Wi-Fi mode after access point start failure (error \(clearMode))"
                )
            }
        }
    }

    /// Disables and removes the access-point role while the caller holds the
    /// driver locks. A remaining station role is preserved (the driver is
    /// restarted in station mode after the AP is removed).
    private static func detachAccessPointLocked() {
        let logger = Logger(label: "ESPWiFi")
        let stationAttached = state.stationNetif != nil

        if state.accessPointStarted {
            if state.driverStarted {
                let stopResult = esp_wifi_stop()
                if stopResult == EspError.ok.code {
                    state.driverStarted = false
                } else {
                    logger.warning(
                        "Failed to stop the Wi-Fi driver while detaching the access point (error \(stopResult))"
                    )
                }
            }
            let remainingMode: wifi_mode_t = stationAttached ? WIFI_MODE_STA : WIFI_MODE_NULL
            let modeResult = esp_wifi_set_mode(remainingMode)
            if modeResult != EspError.ok.code {
                logger.warning(
                    "Failed to clear Wi-Fi access point mode (error \(modeResult))"
                )
            }
            state.accessPointStarted = false
            if stationAttached {
                let startResult = esp_wifi_start()
                if startResult == EspError.ok.code {
                    state.driverStarted = true
                } else {
                    logger.warning(
                        "Failed to restart the Wi-Fi driver for the station interface (error \(startResult))"
                    )
                }
            }
        } else {
            state.accessPointStarted = false
        }

        if let netif = state.accessPointNetif {
            esp_netif_destroy_default_wifi(UnsafeMutableRawPointer(netif))
            state.accessPointNetif = nil
        }
    }

    /// Removes the station role's netif and mode while the caller holds the
    /// driver locks. A running access point is preserved.
    private static func detachStationLocked() {
        let logger = Logger(label: "ESPWiFi")
        guard state.stationNetif != nil else { return }

        let accessPointActive = state.accessPointStarted && state.accessPointNetif != nil
        if state.driverStarted {
            if accessPointActive {
                // Remove the station interface from a running APSTA stack
                // without restarting the configured access point.
                let modeResult = esp_wifi_set_mode(WIFI_MODE_AP)
                if modeResult != EspError.ok.code {
                    logger.warning(
                        "Failed to remove Wi-Fi station mode while the access point is active (error \(modeResult))"
                    )
                }
            } else {
                let stopResult = esp_wifi_stop()
                if stopResult == EspError.ok.code {
                    state.driverStarted = false
                } else {
                    logger.warning(
                        "Failed to stop the Wi-Fi driver while detaching the station (error \(stopResult))"
                    )
                }
                let modeResult = esp_wifi_set_mode(WIFI_MODE_NULL)
                if modeResult != EspError.ok.code {
                    logger.warning("Failed to clear Wi-Fi station mode (error \(modeResult))")
                }
            }
        }

        if let netif = state.stationNetif {
            esp_netif_destroy_default_wifi(UnsafeMutableRawPointer(netif))
            state.stationNetif = nil
        }
    }

    /// Stops and releases the shared stack in reverse initialization order.
    ///
    /// Returns the error that stopped the teardown, leaving the remaining
    /// resources recorded in `state` so a later call can retry them, or `nil`
    /// when everything was released.
    private static func teardownStack() -> EspError? {
        let logger = Logger(label: "ESPWiFi")

        if state.driverStarted {
            let stopResult = esp_wifi_stop()
            guard stopResult == EspError.ok.code else {
                logger.warning("Failed to stop the Wi-Fi driver (error \(stopResult))")
                return EspError(code: stopResult)
            }
            state.driverStarted = false
        }
        state.accessPointStarted = false

        if state.driverInitialized {
            let deinitResult = esp_wifi_deinit()
            guard deinitResult == EspError.ok.code else {
                logger.warning("Failed to deinitialize the Wi-Fi driver (error \(deinitResult))")
                return EspError(code: deinitResult)
            }
            state.driverInitialized = false
        }

        if let netif = state.accessPointNetif {
            esp_netif_destroy_default_wifi(UnsafeMutableRawPointer(netif))
            state.accessPointNetif = nil
        }

        if let netif = state.stationNetif {
            esp_netif_destroy_default_wifi(UnsafeMutableRawPointer(netif))
            state.stationNetif = nil
        }

        if state.ownsEventLoop {
            let deleteResult = esp_event_loop_delete_default()
            guard deleteResult == EspError.ok.code
                || deleteResult == EspError.invalidState.code else {
                logger.warning("Failed to delete the default event loop (error \(deleteResult))")
                return EspError(code: deleteResult)
            }
            state.ownsEventLoop = false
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

    // MARK: - Record conversion

    private static func makeAccessPoint(from record: wifi_ap_record_t) -> WirelessAccessPoint {
        let ssid = withUnsafeBytes(of: record.ssid) { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[0..<end], as: UTF8.self)
        }
        return WirelessAccessPoint(
            ssid: ssid,
            rssi: Int(record.rssi),
            channel: record.primary,
            authenticationMode: authenticationMode(from: record.authmode)
        )
    }

    private static func authenticationMode(
        from mode: wifi_auth_mode_t
    ) -> WirelessAuthenticationMode {
        switch mode {
        case WIFI_AUTH_OPEN: return .open
        case WIFI_AUTH_WEP: return .wep
        case WIFI_AUTH_WPA_PSK: return .wpaPersonal
        case WIFI_AUTH_WPA2_PSK: return .wpa2Personal
        case WIFI_AUTH_WPA_WPA2_PSK: return .wpaOrWpa2Personal
        case WIFI_AUTH_ENTERPRISE: return .wpa2Enterprise
        case WIFI_AUTH_WPA_ENTERPRISE: return .wpaEnterprise
        case WIFI_AUTH_WPA3_PSK: return .wpa3Personal
        case WIFI_AUTH_WPA2_WPA3_PSK: return .wpa2OrWpa3Personal
        case WIFI_AUTH_WAPI_PSK: return .wapiPersonal
        case WIFI_AUTH_OWE: return .owe
        case WIFI_AUTH_WPA3_ENT_192: return .wpa3Enterprise192Bit
        case WIFI_AUTH_DPP: return .dpp
        case WIFI_AUTH_WPA3_ENTERPRISE: return .wpa3Enterprise
        case WIFI_AUTH_WPA2_WPA3_ENTERPRISE: return .wpa2OrWpa3Enterprise
        default: return .unknown
        }
    }
}

/// A reference-counted lease on the shared Wi-Fi driver stack.
///
/// Release it explicitly with ``release()`` when done; `deinit` releases it if
/// the owner forgot. Calling ``release()`` more than once has no further
/// effect, so the shared stack is never torn down twice by one lease.
final class WirelessDriverLease {
    private let role: WirelessInterfaceRole
    private var isReleased = false

    fileprivate init(role: WirelessInterfaceRole) {
        self.role = role
    }

    /// Releases this lease. Each release detaches the role's resources; the
    /// last release stops and deinitializes the shared Wi-Fi driver stack.
    func release() {
        guard !isReleased else { return }
        isReleased = true
        WirelessDriver.release(interface: role)
    }

    deinit {
        release()
    }
}
