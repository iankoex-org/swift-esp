/// A Wi-Fi access point discovered by a scan.
///
/// This is a plain value snapshot; it holds no driver resources and remains
/// valid after the scan (and the Wi-Fi driver) is released.
public struct WirelessAccessPoint: Sendable, Equatable {
    /// The network name (SSID) decoded from the scan record as UTF-8.
    ///
    /// Invalid UTF-8 sequences are replaced; a hidden network has an empty
    /// SSID.
    public let ssid: String

    /// Signal strength in dBm (for example `-59`). Stronger signals are closer
    /// to zero; slightly positive values are possible very close to the AP.
    public let rssi: Int

    /// Primary radio channel (1...14 for 2.4 GHz).
    public let channel: UInt8

    /// Security/authentication mode advertised by the access point.
    public let authenticationMode: WirelessAuthenticationMode

    /// Creates an access point snapshot.
    ///
    /// - Parameters:
    ///   - ssid: Network name.
    ///   - rssi: Signal strength in dBm.
    ///   - channel: Primary radio channel.
    ///   - authenticationMode: Advertised security mode.
    public init(
        ssid: String,
        rssi: Int,
        channel: UInt8,
        authenticationMode: WirelessAuthenticationMode
    ) {
        self.ssid = ssid
        self.rssi = rssi
        self.channel = channel
        self.authenticationMode = authenticationMode
    }
}
