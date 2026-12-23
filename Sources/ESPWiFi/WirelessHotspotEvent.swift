/// A client station observed by a software access point.
///
/// This is a plain value snapshot; it holds no driver resources.
public struct WirelessClient: Sendable, Equatable {
    /// Link-layer address formatted as six lowercase hexadecimal bytes
    /// separated by colons, for example `30:ae:a4:80:45:68`.
    public let address: String

    /// Association identifier assigned to the client by the access point.
    public let associationID: Int

    /// Creates a client snapshot.
    ///
    /// - Parameters:
    ///   - address: Link-layer address in `aa:bb:cc:dd:ee:ff` form.
    ///   - associationID: Association identifier assigned by the access point.
    public init(address: String, associationID: Int) {
        self.address = address
        self.associationID = associationID
    }
}

/// Events reported by a ``WirelessHotspot``.
public enum WirelessHotspotEvent: Sendable, Equatable {
    /// A client station joined the access point.
    case clientConnected(WirelessClient)

    /// A client station left the access point.
    ///
    /// `reason` is the IEEE 802.11 disconnection reason code reported by the
    /// Wi-Fi driver.
    case clientDisconnected(WirelessClient, reason: Int)
}
