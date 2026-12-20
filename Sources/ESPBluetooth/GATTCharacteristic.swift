/// A characteristic definition in a ``GATTService``.
///
/// A characteristic is a value type describing a GATT attribute: its UUID,
/// properties (read, write, notify, …), optional initial value and the largest
/// value it can hold. Register the containing service with
/// ``BluetoothPeripheral/addService(_:)``; write payloads are delivered to the
/// handler installed with
/// ``BluetoothPeripheral/onWrite(to:_:)`` and notifications are sent with
/// ``BluetoothPeripheral/notify(_:value:confirmationRequired:)``.
public struct GATTCharacteristic: Sendable {
    /// The characteristic UUID.
    public let uuid: BluetoothUUID

    /// The operations the peer may perform on the characteristic.
    ///
    /// Must contain at least one of ``GATTCharacteristicProperties/read``,
    /// ``GATTCharacteristicProperties/write``,
    /// ``GATTCharacteristicProperties/writeWithoutResponse``,
    /// ``GATTCharacteristicProperties/notify`` or
    /// ``GATTCharacteristicProperties/indicate``.
    public let properties: GATTCharacteristicProperties

    /// The initial value stored for the characteristic (empty by default).
    public let initialValue: [UInt8]

    /// The largest value, in bytes, that the characteristic can store or
    /// notify (1 to 512; defaults to 512).
    public let maximumValueLength: Int

    /// Creates a characteristic definition.
    ///
    /// - Parameters:
    ///   - uuid: Characteristic UUID.
    ///   - properties: Supported GATT operations.
    ///   - initialValue: Initial value bytes. Must not be longer than
    ///     `maximumValueLength`.
    ///   - maximumValueLength: Maximum value length in bytes, 1 to 512.
    ///     Defaults to 512.
    public init(
        uuid: BluetoothUUID,
        properties: GATTCharacteristicProperties,
        initialValue: [UInt8] = [],
        maximumValueLength: Int = 512
    ) {
        self.uuid = uuid
        self.properties = properties
        self.initialValue = initialValue
        self.maximumValueLength = maximumValueLength
    }
}
