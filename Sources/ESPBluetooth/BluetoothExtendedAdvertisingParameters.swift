/// The physical layer used by a Bluetooth Low Energy extended advertisement.
public enum BluetoothAdvertisingPHY: Sendable, Equatable {
    /// LE 1M PHY, the default and most compatible PHY.
    case oneM

    /// LE 2M PHY, supported on the secondary advertising channel only.
    case twoM

    /// LE Coded PHY (long range).
    case coded
}

/// The advertising properties of a Bluetooth Low Energy extended
/// advertisement set.
public enum BluetoothExtendedAdvertisingProperties: Sendable, Equatable {
    /// Non-connectable, non-scannable undirected advertising.
    case nonConnectableNonScannable

    /// Connectable extended advertising.
    case connectable

    /// Scannable extended advertising (not connectable).
    case scannable

    /// Legacy connectable and scannable undirected advertising
    /// (`ADV_IND`) carried by an extended advertising set.
    case legacyConnectable

    /// Legacy scannable undirected advertising (`ADV_SCAN_IND`) carried by
    /// an extended advertising set. Carries advertising data directly in the
    /// legacy PDU; scan response data is optional.
    case legacyScannable

    /// Legacy non-connectable, non-scannable undirected advertising
    /// (`ADV_NONCONN_IND`) carried by an extended advertising set.
    case legacyNonConnectable
}

/// Configuration for one Bluetooth Low Energy extended advertising set.
///
/// Extended advertising sets are identified by an instance index in
/// `0...` (the controller's configured number of sets minus one). Each set has
/// its own interval, PHY selection and advertising set identifier (`sid`),
/// and can advertise raw payload bytes independently of the other sets.
///
/// ```swift
/// let parameters = BluetoothExtendedAdvertisingParameters(
///     properties: .connectable,
///     intervalMilliseconds: 30,
///     primaryPHY: .oneM,
///     secondaryPHY: .oneM,
///     sid: 0
/// )
/// ```
public struct BluetoothExtendedAdvertisingParameters: Sendable, Equatable {
    /// Whether the advertisement is connectable, scannable or legacy.
    public let properties: BluetoothExtendedAdvertisingProperties

    /// Advertising interval in milliseconds, used for both the minimum and
    /// maximum interval. Valid values are 20 to 10,485,759 milliseconds
    /// (20 ms to the 24-bit 0.625 ms interval limit).
    public let intervalMilliseconds: UInt32

    /// PHY used for the primary advertising channel. Must be ``oneM`` or
    /// ``coded``; ``twoM`` is not valid on the primary channel.
    public let primaryPHY: BluetoothAdvertisingPHY

    /// PHY used for the secondary advertising channel and aux packets.
    public let secondaryPHY: BluetoothAdvertisingPHY

    /// Advertising set identifier, `0...15`.
    public let sid: UInt8

    /// Creates extended advertising set parameters.
    ///
    /// - Parameters:
    ///   - properties: Connectable, scannable or legacy advertising type.
    ///   - intervalMilliseconds: Advertising interval in milliseconds
    ///     (20 to 10,485,759).
    ///   - primaryPHY: Primary channel PHY (``oneM`` or ``coded``).
    ///   - secondaryPHY: Secondary channel PHY.
    ///   - sid: Advertising set identifier (0 to 15).
    public init(
        properties: BluetoothExtendedAdvertisingProperties,
        intervalMilliseconds: UInt32,
        primaryPHY: BluetoothAdvertisingPHY,
        secondaryPHY: BluetoothAdvertisingPHY,
        sid: UInt8
    ) {
        self.properties = properties
        self.intervalMilliseconds = intervalMilliseconds
        self.primaryPHY = primaryPHY
        self.secondaryPHY = secondaryPHY
        self.sid = sid
    }
}

/// Configuration for periodic advertising enabled on an extended advertising
/// set.
public struct BluetoothPeriodicAdvertisingParameters: Sendable, Equatable {
    /// Periodic advertising interval in milliseconds, used for both the
    /// minimum and maximum interval. Valid whole-millisecond inputs are 8 to
    /// 81,918 milliseconds, mapping to the 16-bit 1.25 ms interval units
    /// (6 to 65,534; the 7.5 ms minimum representable interval requires
    /// fractional milliseconds, so 7 ms is rejected).
    public let intervalMilliseconds: UInt32

    /// Whether the periodic advertising packet header includes the transmit
    /// power level.
    public let includesTransmitPower: Bool

    /// Creates periodic advertising parameters.
    ///
    /// - Parameters:
    ///   - intervalMilliseconds: Periodic interval in milliseconds
    ///     (whole-millisecond inputs 8 to 81,918; 7.5 ms minimum representable).
    ///   - includesTransmitPower: Whether to include the transmit power level
    ///     in the periodic advertising header. Defaults to `false`.
    public init(
        intervalMilliseconds: UInt32,
        includesTransmitPower: Bool = false
    ) {
        self.intervalMilliseconds = intervalMilliseconds
        self.includesTransmitPower = includesTransmitPower
    }
}

/// One extended advertising set hosted by a ``BluetoothExtendedAdvertiser``.
///
/// A set is configured completely before it starts: extended parameters, an
/// optional static random address, raw advertising data, an optional raw
/// scan response and, optionally, periodic advertising parameters and raw
/// periodic data. Sets are started together by the advertiser in array
/// order; the array position is the controller instance index, so the first
/// set uses instance `0`, the second instance `1`, and so on. Keep
/// ``BluetoothExtendedAdvertisingParameters/sid`` equal to the instance
/// index, as upstream examples do.
public struct BluetoothExtendedAdvertisingSet: Sendable, Equatable {
    /// Extended advertising parameters for this set.
    public let parameters: BluetoothExtendedAdvertisingParameters

    /// Complete raw extended advertising payload bytes (0 to 255 bytes for
    /// extended sets, 0 to 31 bytes for legacy sets). An empty array leaves
    /// the advertising data unconfigured, as upstream does for scannable
    /// extended sets; a ``BluetoothExtendedAdvertisingProperties/scannable``
    /// extended set must use an empty payload and carry its data in
    /// ``scanResponseData``. Legacy sets (``legacyConnectable``,
    /// ``legacyScannable``, ``legacyNonConnectable``) carry their advertising
    /// data here; scan response data remains optional and separate.
    public let advertisingData: [UInt8]

    /// Complete raw extended scan response payload bytes (1 to 255 bytes for
    /// extended sets, 1 to 31 bytes for legacy sets), or `nil` for no scan
    /// response. Only a ``BluetoothExtendedAdvertisingProperties/scannable``,
    /// ``BluetoothExtendedAdvertisingProperties/legacyConnectable`` or
    /// ``BluetoothExtendedAdvertisingProperties/legacyScannable`` set can
    /// carry a scan response.
    public let scanResponseData: [UInt8]?

    /// Periodic advertising parameters for this set, or `nil` when the set
    /// does not use periodic advertising.
    public let periodicParameters: BluetoothPeriodicAdvertisingParameters?

    /// Complete raw periodic advertising payload bytes (1 to 255 bytes), or
    /// `nil` to start periodic advertising without periodic data. Requires
    /// ``periodicParameters``.
    public let periodicData: [UInt8]?

    /// Whether the advertiser assigns a freshly created static random
    /// address to this set before configuring its advertising data.
    /// When `false`, the set advertises from the controller's public
    /// device address. Defaults to `true`, matching upstream
    /// extended-advertising examples.
    public let usesStaticRandomAddress: Bool

    /// Creates one extended advertising set configuration.
    ///
    /// - Parameters:
    ///   - parameters: Extended advertising parameters for the set.
    ///   - advertisingData: Raw extended advertising payload bytes; empty
    ///     when no advertising data is configured (required for extended
    ///     ``BluetoothExtendedAdvertisingProperties/scannable`` sets).
    ///   - scanResponseData: Raw extended scan response payload bytes, or
    ///     `nil` for no scan response.
    ///   - periodicParameters: Periodic advertising parameters, or `nil`.
    ///   - periodicData: Raw periodic advertising payload bytes, or `nil`.
    ///   - usesStaticRandomAddress: Whether to assign a static random
    ///     address to the set. Defaults to `true`.
    public init(
        parameters: BluetoothExtendedAdvertisingParameters,
        advertisingData: [UInt8],
        scanResponseData: [UInt8]? = nil,
        periodicParameters: BluetoothPeriodicAdvertisingParameters? = nil,
        periodicData: [UInt8]? = nil,
        usesStaticRandomAddress: Bool = true
    ) {
        self.parameters = parameters
        self.advertisingData = advertisingData
        self.scanResponseData = scanResponseData
        self.periodicParameters = periodicParameters
        self.periodicData = periodicData
        self.usesStaticRandomAddress = usesStaticRandomAddress
    }
}
