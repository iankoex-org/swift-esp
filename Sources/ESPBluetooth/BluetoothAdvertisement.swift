/// How a Bluetooth Low Energy legacy advertisement responds to peers.
public enum BluetoothAdvertisingMode: Sendable, Equatable {
    /// Connectable undirected advertising (`ADV_IND`). Peers may scan for the
    /// device, request the scan response, and connect to it.
    case connectable

    /// Scannable undirected advertising (`ADV_SCAN_IND`). Peers may scan for
    /// the device and request the scan response, but cannot connect to it.
    case scannable

    /// Non-connectable, non-scannable undirected advertising
    /// (`ADV_NONCONN_IND`), used by broadcast-only beacons.
    case nonConnectable
}

/// Configuration for a Bluetooth Low Energy legacy advertisement.
///
/// By default the advertisement carries the device's local name in the
/// primary advertising packet (together with the flags element) and up to one
/// service UUID in the scan response. The name is limited to 26 UTF-8 bytes,
/// or 23 bytes when ``includesTransmitPower`` is `true`, so the primary packet
/// fits in the 31-byte legacy advertising payload. At most one service UUID is
/// supported because Bluedroid's legacy scan response accepts a single
/// 128-bit UUID list element.
///
/// For beacon-style formats (iBeacon, Eddystone, custom manufacturer data)
/// supply the complete legacy advertising payload in ``rawAdvertisingData``
/// and, optionally, the scan response payload in ``rawScanResponseData``.
/// Raw payloads are transmitted verbatim and must fit in the 31-byte legacy
/// advertising payload. When raw data is supplied, ``name`` is still used as
/// the GAP device name but is not added to the advertising packet.
public struct BluetoothAdvertisement: Sendable, Equatable {
    /// The local name advertised and reported by the GAP Device Name
    /// characteristic.
    public let name: String

    /// Service UUIDs included in the scan response (currently at most one).
    ///
    /// A 16-bit UUID is advertised using its standard 128-bit Bluetooth Base
    /// UUID expansion. Must be empty when raw payload data is supplied.
    public let serviceUUIDs: [BluetoothUUID]

    /// Whether the primary advertising packet includes the transmit power
    /// level.
    public let includesTransmitPower: Bool

    /// Whether the advertisement is connectable, scannable or broadcast-only.
    public let mode: BluetoothAdvertisingMode

    /// Complete raw legacy advertising payload bytes, or `nil` to let the SDK
    /// build the primary packet from ``name``, ``includesTransmitPower`` and
    /// the flags element.
    ///
    /// When set, the bytes are sent verbatim (1 to 31 bytes) and `serviceUUIDs`
    /// must be empty and `includesTransmitPower` must be `false`.
    public let rawAdvertisingData: [UInt8]?

    /// Complete raw legacy scan response payload bytes, or `nil` when the SDK
    /// builds a structured scan response from ``serviceUUIDs`` (or sends no
    /// scan response).
    ///
    /// When set, the bytes are sent verbatim (1 to 31 bytes) and
    /// `serviceUUIDs` must be empty. A non-connectable, non-scannable
    /// advertisement cannot carry a scan response.
    public let rawScanResponseData: [UInt8]?

    /// Creates an advertisement configuration.
    ///
    /// - Parameters:
    ///   - name: The local name (1 to 26 UTF-8 bytes, or 1 to 23 bytes when
    ///     `includesTransmitPower` is `true`).
    ///   - serviceUUIDs: Service UUIDs for the scan response; currently at
    ///     most one UUID. Must be empty when raw payload data is supplied.
    ///   - includesTransmitPower: Whether to include the transmit power level
    ///     in the primary advertising packet. Defaults to `false`. Must be
    ///     `false` when `rawAdvertisingData` is supplied.
    ///   - mode: Advertising mode; defaults to `.connectable`.
    ///   - rawAdvertisingData: Raw legacy advertising payload bytes, or `nil`.
    ///   - rawScanResponseData: Raw legacy scan response payload bytes, or
    ///     `nil`.
    public init(
        name: String,
        serviceUUIDs: [BluetoothUUID] = [],
        includesTransmitPower: Bool = false,
        mode: BluetoothAdvertisingMode = .connectable,
        rawAdvertisingData: [UInt8]? = nil,
        rawScanResponseData: [UInt8]? = nil
    ) {
        self.name = name
        self.serviceUUIDs = serviceUUIDs
        self.includesTransmitPower = includesTransmitPower
        self.mode = mode
        self.rawAdvertisingData = rawAdvertisingData
        self.rawScanResponseData = rawScanResponseData
    }
}
