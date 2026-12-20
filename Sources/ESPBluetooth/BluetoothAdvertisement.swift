/// Configuration for a Bluetooth Low Energy legacy advertisement.
///
/// The advertisement carries the device's local name in the primary
/// advertising packet (together with the flags element) and up to one service
/// UUID in the scan response. The name is limited to 26 UTF-8 bytes, or 23
/// bytes when ``includesTransmitPower`` is `true`, so the primary packet fits
/// in the 31-byte legacy advertising payload. At most one service UUID is
/// supported because Bluedroid's legacy scan response accepts a single
/// 128-bit UUID list element.
public struct BluetoothAdvertisement: Sendable, Equatable {
    /// The local name advertised and reported by the GAP Device Name
    /// characteristic.
    public let name: String

    /// Service UUIDs included in the scan response (currently at most one).
    ///
    /// A 16-bit UUID is advertised using its standard 128-bit Bluetooth Base
    /// UUID expansion.
    public let serviceUUIDs: [BluetoothUUID]

    /// Whether the primary advertising packet includes the transmit power
    /// level.
    public let includesTransmitPower: Bool

    /// Creates an advertisement configuration.
    ///
    /// - Parameters:
    ///   - name: The local name (1 to 26 UTF-8 bytes, or 1 to 23 bytes when
    ///     `includesTransmitPower` is `true`).
    ///   - serviceUUIDs: Service UUIDs for the scan response; currently at
    ///     most one UUID.
    ///   - includesTransmitPower: Whether to include the transmit power level
    ///     in the primary advertising packet. Defaults to `false`.
    public init(
        name: String,
        serviceUUIDs: [BluetoothUUID] = [],
        includesTransmitPower: Bool = false
    ) {
        self.name = name
        self.serviceUUIDs = serviceUUIDs
        self.includesTransmitPower = includesTransmitPower
    }
}
