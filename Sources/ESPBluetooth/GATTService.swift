/// A primary GATT service and its characteristics.
///
/// A service is a plain value description. Pass it to
/// ``BluetoothPeripheral/addService(_:)`` to build the GATT attribute table
/// and start the service. Each ``BluetoothPeripheral`` currently hosts one
/// service with 1 to 8 characteristics.
public struct GATTService: Sendable {
    /// The primary service UUID.
    public let uuid: BluetoothUUID

    /// The characteristics exposed by the service, in attribute order.
    public let characteristics: [GATTCharacteristic]

    /// Creates a service definition.
    ///
    /// - Parameters:
    ///   - uuid: Primary service UUID.
    ///   - characteristics: Characteristics to expose, in discovery order.
    public init(uuid: BluetoothUUID, characteristics: [GATTCharacteristic]) {
        self.uuid = uuid
        self.characteristics = characteristics
    }
}
