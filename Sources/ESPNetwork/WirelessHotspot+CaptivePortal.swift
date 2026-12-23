import CESPNetwork
import ESPCore
import ESPWiFi

extension WirelessHotspot {
    /// The IPv4 address currently assigned to the default soft-AP network
    /// interface, or `nil` when the interface is not available.
    ///
    /// The default ESP-IDF soft-AP interface has the address `192.168.4.1`
    /// after ``WirelessHotspot/start()``.
    public var ipv4Address: IPv4Address? {
        var octets = [UInt8](repeating: 0, count: 4)
        let result = octets.withUnsafeMutableBufferPointer { buffer in
            shim_network_get_softap_ipv4(buffer.baseAddress)
        }
        guard result == EspError.ok.code else {
            return nil
        }
        return IPv4Address(octets: octets)
    }

    /// Enables the soft-AP DHCP server's captive portal option (DHCP option
    /// 114) advertising `http://<soft-AP IPv4 address>` to clients.
    ///
    /// Mirrors the upstream captive portal example: stops the DHCP server,
    /// sets the captive portal URI option to the soft-AP address, and starts
    /// the DHCP server again. Call this after ``WirelessHotspot/start()``.
    ///
    /// - Returns: The soft-AP IPv4 address advertised in the URI.
    /// - Throws: `EspError.invalidState` when the hot spot is not running;
    ///   `EspError.notFound` when the soft-AP interface has no address;
    ///   otherwise the ESP-IDF error code if the DHCP option cannot be set.
    @discardableResult
    public func enableDHCPCaptivePortal() throws(EspError) -> IPv4Address {
        guard isRunning else {
            Logger(label: "ESPNetwork").error("Soft-AP is not running")
            throw EspError.invalidState
        }
        guard let address = ipv4Address else {
            Logger(label: "ESPNetwork").error("Soft-AP IPv4 address is not available")
            throw EspError.notFound
        }
        let octets = address.octets
        let result = octets.withUnsafeBufferPointer { buffer in
            shim_network_enable_dhcp_captive_portal(buffer.baseAddress)
        }
        guard result == EspError.ok.code else {
            Logger(label: "ESPNetwork").error(
                "Failed to enable the DHCP captive portal option (error \(result))"
            )
            throw EspError(code: result)
        }
        return address
    }
}
