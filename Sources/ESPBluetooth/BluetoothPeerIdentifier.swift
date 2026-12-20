/// The Bluetooth device address of a connected peer.
///
/// A peer identifier is a plain 6-byte value in canonical big-endian display
/// order (`bytes[0]` is the most significant octet, the way addresses are
/// normally printed as `AA:BB:CC:DD:EE:FF`).
public struct BluetoothPeerIdentifier: Sendable, Equatable, Hashable {
    /// The 6 address octets in canonical big-endian order.
    public let bytes: [UInt8]

    /// Creates a peer identifier from 6 address octets.
    ///
    /// - Parameter bytes: Exactly 6 bytes in canonical display order.
    /// - Returns: `nil` when `bytes` does not contain exactly 6 bytes.
    public init?(bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.bytes = bytes
    }

    /// Creates an identifier from bytes already validated by the SDK.
    init(uncheckedBytes: [UInt8]) {
        self.bytes = uncheckedBytes
    }

    /// The address formatted as uppercase colon-separated hexadecimal, for
    /// example `"AA:BB:CC:DD:EE:FF"`.
    public var address: String {
        var output: [UInt8] = []
        output.reserveCapacity(17)
        for (index, byte) in bytes.enumerated() {
            if index > 0 {
                output.append(UInt8(ascii: ":"))
            }
            let high = byte >> 4
            let low = byte & 0x0F
            output.append(high < 10 ? UInt8(ascii: "0") + high : UInt8(ascii: "A") + high - 10)
            output.append(low < 10 ? UInt8(ascii: "0") + low : UInt8(ascii: "A") + low - 10)
        }
        return String(decoding: output, as: UTF8.self)
    }
}
