import CESPWiFi
import ESPCore

/// A Wi-Fi software access point (SoftAP) hosted by the device.
///
/// `WirelessHotspot` owns a lease on the SDK's shared Wi-Fi driver stack,
/// creates the default access-point network interface, applies the access
/// point configuration when ``start()`` is called, and releases its lease and
/// event handler in ``stop()`` or `deinit`. Only one `WirelessHotspot` can be
/// active at a time because ESP-IDF has a single default soft-AP interface.
///
/// ```swift
/// let hotspot = try WirelessHotspot(ssid: "Swift-ESP", password: "secret-password")
/// hotspot.onEvent { event in
///     // Runs on the ESP-IDF default event-loop task; keep it short.
/// }
/// try hotspot.start()
/// // ... keep the app running; call stop() when finished
/// ```
///
/// Initialization initializes NVS, the default event loop, the default
/// access-point network interface and the Wi-Fi driver if no other `ESPWiFi`
/// object holds the shared driver. Initialization does not change the
/// operating mode to AP/APSTA and does not enable the access point: ``start()``
/// switches the mode, applies the access point configuration, and only then
/// starts the driver so no unconfigured softAP is ever exposed. If another
/// owner has the driver running, ``start()`` stops it before the mode switch
/// and restarts it afterwards. When the last owner releases its lease, the
/// driver, network interface, event loop and NVS are torn down in reverse
/// order.
///
/// `init` and `start()` throw typed `EspError` values: `invalidArg` for an
/// invalid SSID, password, channel, client limit or security mode;
/// `invalidState` when another hotspot is already active or the hotspot has
/// stopped; or the underlying ESP-IDF error code from driver setup.
public final class WirelessHotspot {
    /// The network name (SSID) advertised by the access point.
    public let ssid: String

    /// Primary radio channel (1...13 for 2.4 GHz) or `0` for automatic
    /// selection.
    public let channel: UInt8

    /// Security mode used by the access point.
    public let security: WirelessHotspotSecurity

    /// Whether the access point has been started and not yet stopped.
    public var isRunning: Bool {
        mutex.lock()
        defer { mutex.unlock() }
        return started && !stopped
    }

    private let lease: WirelessDriverLease
    private let passwordBytes: [UInt8]
    private let maximumClients: UInt8
    private let isHidden: Bool
    private let eventBox: WirelessHotspotEventBox
    private let logger = Logger(label: "ESPWiFi")
    private let mutex = ESP.Mutex()
    private let controlMutex = ESP.Mutex()
    private var stopped = false
    private var started = false
    private var handlerInstance: esp_event_handler_instance_t?
    private var handlerBoxRetain: Unmanaged<WirelessHotspotEventBox>?

    /// Creates a software access point configuration and acquires the shared
    /// Wi-Fi driver.
    ///
    /// The access point is not started until ``start()`` is called. The SSID
    /// must be 1 to 32 UTF-8 bytes. A non-empty password must be 8 to 63 UTF-8
    /// bytes; an empty password selects ``WirelessHotspotSecurity/open`` when
    /// `security` is `nil`.
    ///
    /// - Parameters:
    ///   - ssid: Network name (1 to 32 UTF-8 bytes).
    ///   - password: WPA passphrase (8 to 63 UTF-8 bytes), or empty for an
    ///     open network.
    ///   - channel: Primary radio channel (1 to 13), or `0` for automatic
    ///     channel selection. Defaults to channel 1, matching upstream.
    ///   - maximumClients: Maximum number of associated stations (1 to 15).
    ///   - isHidden: Whether to hide the SSID from beacons. Defaults to
    ///     `false`.
    ///   - security: Security mode, or `nil` to select ``WirelessHotspotSecurity/open``
    ///     for an empty password and ``WirelessHotspotSecurity/wpa3Personal``
    ///     otherwise (matching the upstream example's ESP32-C6 defaults).
    /// - Throws: `EspError.invalidArg` when a parameter is invalid;
    ///   `EspError.invalidState` when another access point is active; or the
    ///   ESP-IDF error code when NVS, netif, the event loop, the Wi-Fi driver
    ///   or event-handler registration fails.
    public init(
        ssid: String,
        password: String = "",
        channel: UInt8 = 1,
        maximumClients: Int = 4,
        isHidden: Bool = false,
        security: WirelessHotspotSecurity? = nil
    ) throws(EspError) {
        let logger = Logger(label: "ESPWiFi")
        let ssidBytes = Array(ssid.utf8)
        let passwordBytes = Array(password.utf8)

        guard !ssidBytes.isEmpty, ssidBytes.count <= 32 else {
            logger.error("Invalid access point SSID length")
            throw EspError.invalidArg
        }
        guard passwordBytes.count <= 63,
            passwordBytes.isEmpty || passwordBytes.count >= 8 else {
            logger.error("Invalid access point password length")
            throw EspError.invalidArg
        }
        guard channel <= 13 else {
            logger.error("Invalid access point channel")
            throw EspError.invalidArg
        }
        guard maximumClients >= 1, maximumClients <= 15 else {
            logger.error("Invalid access point client limit")
            throw EspError.invalidArg
        }

        let resolvedSecurity: WirelessHotspotSecurity
        if let security {
            guard security.requiresPassword == !passwordBytes.isEmpty else {
                logger.error("Access point security mode does not match the password")
                throw EspError.invalidArg
            }
            resolvedSecurity = security
        } else {
            resolvedSecurity = passwordBytes.isEmpty ? .open : .wpa3Personal
        }

        let lease = try WirelessDriver.acquire(interface: .accessPoint)
        let eventBox = WirelessHotspotEventBox()
        self.lease = lease
        self.eventBox = eventBox
        self.ssid = ssid
        self.passwordBytes = passwordBytes
        self.channel = channel
        self.maximumClients = UInt8(maximumClients)
        self.isHidden = isHidden
        self.security = resolvedSecurity

        // The event handler retains the box (not the hotspot) until stop()
        // unregisters it successfully. If registration fails, release the
        // extra retain and the AP lease (which detaches the AP role).
        var instance: esp_event_handler_instance_t?
        let retainedBox = Unmanaged.passRetained(eventBox)
        let registerResult = esp_event_handler_instance_register(
            WIFI_EVENT,
            ESP_EVENT_ANY_ID,
            wirelessHotspotEventHandler,
            retainedBox.toOpaque(),
            &instance
        )
        guard registerResult == EspError.ok.code, instance != nil else {
            retainedBox.release()
            logger.error("Failed to register the access point event handler (error \(registerResult))")
            lease.release()
            throw registerResult == EspError.ok.code
                ? EspError(code: EspError.noMem.code)
                : EspError(code: registerResult)
        }
        self.handlerBoxRetain = retainedBox
        self.handlerInstance = instance
    }

    /// Starts advertising the access point.
    ///
    /// Applies the access point configuration and starts the shared Wi-Fi
    /// driver if it is not already running. Calling `start()` while already
    /// running has no effect.
    ///
    /// - Throws: `EspError.invalidState` if the hotspot has been stopped;
    ///   otherwise the ESP-IDF error code from configuration or driver start.
    public func start() throws(EspError) {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        mutex.lock()
        if stopped {
            mutex.unlock()
            throw EspError.invalidState
        }
        if started {
            mutex.unlock()
            return
        }
        let ssid = self.ssid
        let password = self.passwordBytes
        let channel = self.channel
        let maximumClients = self.maximumClients
        let isHidden = self.isHidden
        let security = self.security
        mutex.unlock()

        do {
            try WirelessDriver.startAccessPoint(
                ssid: Array(ssid.utf8),
                password: password,
                channel: channel,
                maximumClients: maximumClients,
                isHidden: isHidden,
                security: security
            )
        } catch {
            throw error
        }

        mutex.lock()
        started = true
        mutex.unlock()
    }

    /// Registers `onEvent` to receive client join and leave events.
    ///
    /// `onEvent` runs on the ESP-IDF default event-loop task, never in an ISR.
    /// Keep it short and do not block; do not call ``stop()`` or ``start()``
    /// from the handler. Re-registering replaces the previous closure. After
    /// ``stop()`` no further events are delivered.
    ///
    /// - Parameter onEvent: Closure invoked for each access-point client
    ///   event.
    public func onEvent(_ onEvent: @escaping (WirelessHotspotEvent) -> Void) {
        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        eventBox.setHandler(onEvent)
        mutex.unlock()
    }

    /// Stops the access point and releases its role on the shared Wi-Fi
    /// driver.
    ///
    /// Idempotent and safe to call from the owning task (not from an event
    /// handler). Clears the event closure and unregisters the event handler
    /// before releasing the lease, so no callback runs after `stop()` returns.
    /// The driver detaches the access-point role even when other `ESPWiFi`
    /// owners still hold leases (preserving their station interface); when the
    /// last lease is released it stops and deinitializes the driver, destroys
    /// the role's network interface, and deletes the default event loop and
    /// NVS if this SDK created them.
    public func stop() {
        controlMutex.lock()
        defer { controlMutex.unlock() }

        mutex.lock()
        if stopped {
            mutex.unlock()
            return
        }
        stopped = true
        started = false
        eventBox.setHandler(nil)
        let instance = handlerInstance
        mutex.unlock()

        if let instance {
            let unregisterResult = esp_event_handler_instance_unregister(
                WIFI_EVENT,
                ESP_EVENT_ANY_ID,
                instance
            )
            if unregisterResult == EspError.ok.code {
                mutex.lock()
                let retained = handlerBoxRetain
                handlerBoxRetain = nil
                handlerInstance = nil
                mutex.unlock()
                retained?.release()
            } else {
                // Keep the event box retained and alive: if unregistration
                // failed, the event loop may still hold a pointer to it. The
                // handler closure was cleared above, so any late callback is a
                // no-op and never touches this hotspot.
                logger.warning(
                    "Failed to unregister the access point event handler (error \(unregisterResult)); keeping the event box alive"
                )
            }
        }
        lease.release()
    }

    deinit {
        stop()
    }
}
