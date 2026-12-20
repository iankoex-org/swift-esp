import CESPWiFi
import ESPCore
import ESPStorage

/// Mutable state of the process-wide Wi-Fi driver, guarded by
/// `WirelessDriver.mutex`.
private final class WirelessDriverState: @unchecked Sendable {
    var leaseCount = 0
    var nvsInitialized = false
    var stationNetif: OpaquePointer?
    var ownsEventLoop = false
    var driverInitialized = false
    var driverStarted = false
    let scanMutex = ESP.Mutex()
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

    /// Acquires a lease on the shared Wi-Fi driver stack, starting it if this
    /// is the first lease.
    ///
    /// - Returns: A lease that must be released exactly once.
    /// - Throws: `EspError` (typed throws) if any initialization step fails;
    ///   partially acquired resources (including NVS) are released before
    ///   throwing.
    static func acquire() throws(EspError) -> WirelessDriverLease {
        mutex.lock()
        defer { mutex.unlock() }

        if state.leaseCount > 0 {
            state.leaseCount += 1
            return WirelessDriverLease()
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
            try initializeStack()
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
        return WirelessDriverLease()
    }

    /// Releases one lease, stopping and destroying the shared stack when no
    /// lease remains.
    fileprivate static func release() {
        mutex.lock()
        defer { mutex.unlock() }

        guard state.leaseCount > 0 else { return }
        state.leaseCount -= 1
        guard state.leaseCount == 0 else { return }

        if teardownStack() != nil {
            Logger(label: "ESPWiFi").warning(
                "Wi-Fi driver teardown did not complete; will retry on the next scan"
            )
        }
    }

    /// Scans for access points while the caller holds a driver lease.
    ///
    /// Calls are serialized because ESP-IDF supports only one active scan.
    static func scanAccessPoints() throws(EspError) -> [WirelessAccessPoint] {
        let logger = Logger(label: "ESPWiFi")
        state.scanMutex.lock()
        defer { state.scanMutex.unlock() }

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
            || state.stationNetif != nil
            || state.ownsEventLoop
    }

    private static func initializeStack() throws(EspError) {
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

        guard let netif = esp_netif_create_default_wifi_sta() else {
            logger.error("Failed to create the default Wi-Fi station interface")
            throw EspError(code: EspError.noMem.code)
        }
        state.stationNetif = netif

        var config = shim_wifi_init_config_default()
        let initResult = esp_wifi_init(&config)
        guard initResult == EspError.ok.code else {
            logger.error("Failed to initialize the Wi-Fi driver (error \(initResult))")
            throw EspError(code: initResult)
        }
        state.driverInitialized = true

        let modeResult = esp_wifi_set_mode(WIFI_MODE_STA)
        guard modeResult == EspError.ok.code else {
            logger.error("Failed to set Wi-Fi station mode (error \(modeResult))")
            throw EspError(code: modeResult)
        }

        let startResult = esp_wifi_start()
        guard startResult == EspError.ok.code else {
            logger.error("Failed to start the Wi-Fi driver (error \(startResult))")
            throw EspError(code: startResult)
        }
        state.driverStarted = true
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

        if state.driverInitialized {
            let deinitResult = esp_wifi_deinit()
            guard deinitResult == EspError.ok.code else {
                logger.warning("Failed to deinitialize the Wi-Fi driver (error \(deinitResult))")
                return EspError(code: deinitResult)
            }
            state.driverInitialized = false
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
    private var isReleased = false

    fileprivate init() {}

    /// Releases this lease. The last release stops and deinitializes the
    /// shared Wi-Fi driver stack.
    func release() {
        guard !isReleased else { return }
        isReleased = true
        WirelessDriver.release()
    }

    deinit {
        release()
    }
}
