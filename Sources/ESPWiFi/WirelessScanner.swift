import ESPCore

/// Scans the surrounding Wi-Fi networks.
///
/// The scanner uses the SDK-owned shared Wi-Fi driver: it acquires the driver
/// stack for the duration of a scan and releases it when the scan ends, so it
/// works on its own and alongside other `ESPWiFi` objects that share the
/// same driver. No setup or teardown calls are needed.
///
/// ```swift
/// let scanner = WirelessScanner()
/// let networks = try scanner.scan()
/// for network in networks {
///     logger.info("\(network.ssid) rssi=\(network.rssi) channel=\(network.channel)")
/// }
/// ```
///
/// `scan()` blocks the calling task for the duration of the scan (typically a
/// few seconds). Concurrent scans are serialized internally; call it from a
/// task that can block, not from an ISR or an event-loop callback.
///
/// `scan()` is `throws(EspError)`; `EspError` comes from `ESPCore`.
///
/// `WirelessScanner` keeps no mutable state and is `Sendable`; each scan
/// acquires and releases its own lease on the shared driver.
public final class WirelessScanner: Sendable {
    /// Creates a scanner.
    ///
    /// The shared Wi-Fi driver is not started until ``scan()`` is called.
    public init() {}

    /// Scans for nearby Wi-Fi access points and returns them in the order
    /// reported by the driver.
    ///
    /// The first call starts the SDK-owned Wi-Fi driver and station interface
    /// if they are not already running; when this scan is the last user of the
    /// shared driver, the driver is stopped again before the call returns.
    ///
    /// - Returns: The discovered access points, or an empty array when none
    ///   were found.
    /// - Throws: `EspError` (typed throws) if NVS, the network interface, the
    ///   event loop, the Wi-Fi driver, or the scan itself fails. Driver
    ///   diagnostics are logged through `ESPCore.Logger` with the label
    ///   `ESPWiFi`.
    public func scan() throws(EspError) -> [WirelessAccessPoint] {
        let lease = try WirelessDriver.acquire()
        defer { lease.release() }
        return try WirelessDriver.scanAccessPoints()
    }
}
