/// The GATT properties of a characteristic, such as readable, writable or
/// notifying.
///
/// Use set-style syntax at the call site:
///
/// ```swift
/// let receive = GATTCharacteristic(
///     uuid: receiveUUID,
///     properties: [.write, .writeWithoutResponse]
/// )
/// let transmit = GATTCharacteristic(uuid: transmitUUID, properties: [.notify])
/// ```
public struct GATTCharacteristicProperties: OptionSet, Sendable, Equatable {
    /// The raw bit mask using Bluetooth GATT characteristic property values.
    public let rawValue: UInt32

    /// Creates a property set from a raw GATT property bit mask.
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// The value can be broadcast.
    public static let broadcast = GATTCharacteristicProperties(rawValue: 1 << 0)
    /// The value can be read by a connected peer.
    public static let read = GATTCharacteristicProperties(rawValue: 1 << 1)
    /// The value can be written without a response.
    public static let writeWithoutResponse = GATTCharacteristicProperties(rawValue: 1 << 2)
    /// The value can be written with a response.
    public static let write = GATTCharacteristicProperties(rawValue: 1 << 3)
    /// The value can be notified to a subscribed peer.
    public static let notify = GATTCharacteristicProperties(rawValue: 1 << 4)
    /// The value can be indicated to a subscribed peer.
    public static let indicate = GATTCharacteristicProperties(rawValue: 1 << 5)

    /// All properties supported by this SDK.
    static let supported: GATTCharacteristicProperties = [
        .broadcast, .read, .writeWithoutResponse, .write, .notify, .indicate,
    ]

    /// Whether this set contains any read or write property.
    var isReadable: Bool { contains(.read) }
    var isWritable: Bool { contains(.write) || contains(.writeWithoutResponse) }
    var isNotifying: Bool { contains(.notify) || contains(.indicate) }

    /// The property bits in the form used by ESP-IDF's GATT table.
    var rawPropertyByte: UInt8 { UInt8(truncatingIfNeeded: rawValue) }
}
