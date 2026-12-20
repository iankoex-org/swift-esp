/// A 16-bit or 128-bit Bluetooth Low Energy UUID (service or characteristic
/// identifier).
///
/// `BluetoothUUID` is a plain value type: it holds no driver resources and
/// contains only the canonical big-endian bytes (2 bytes for a 16-bit UUID or
/// 16 bytes for a 128-bit UUID). No Foundation `UUID` type is used, so the
/// type works on bare-metal Embedded Swift.
///
/// Create identifiers from a 16-bit value or parse them from their canonical
/// string form:
///
/// ```swift
/// let battery = BluetoothUUID(value: 0x180F)
/// guard let service = BluetoothUUID("6e400001-b5a3-f393-e0a9-e50e24dcca9e") else {
///     return
/// }
/// ```
public struct BluetoothUUID: Sendable, Equatable, Hashable {
    /// Canonical big-endian UUID bytes: 2 bytes for a 16-bit UUID, 16 bytes
    /// for a 128-bit UUID.
    public let bytes: [UInt8]

    /// Creates a 16-bit Bluetooth UUID.
    ///
    /// - Parameter value: The 16-bit UUID value, for example `0x180F` for the
    ///   Battery Service.
    public init(value: UInt16) {
        self.bytes = [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    /// Creates a UUID from canonical big-endian bytes.
    ///
    /// - Parameter bytes: Either 2 bytes (16-bit UUID) or 16 bytes (128-bit
    ///   UUID) in canonical display order.
    /// - Returns: `nil` when `bytes` is not 2 or 16 bytes long.
    public init?(bytes: [UInt8]) {
        guard bytes.count == 2 || bytes.count == 16 else { return nil }
        self.bytes = bytes
    }

    /// Parses a UUID from its canonical string form.
    ///
    /// Accepts a 4-digit 16-bit UUID such as `"180D"` (an optional `0x`
    /// prefix is allowed) or a 128-bit UUID such as
    /// `"6e400001-b5a3-f393-e0a9-e50e24dcca9e"`. Dashes and ASCII letter case
    /// are ignored while parsing; any other non-hexadecimal character is
    /// rejected.
    ///
    /// - Parameter text: The textual UUID representation.
    /// - Returns: A UUID, or `nil` when `text` is not a valid 16-bit or
    ///   128-bit UUID.
    public init?(_ text: String) {
        let utf8 = Array(text.utf8)
        var start = 0
        if utf8.count > 2 && utf8[0] == UInt8(ascii: "0")
            && (utf8[1] == UInt8(ascii: "x") || utf8[1] == UInt8(ascii: "X")) {
            start = 2
        }
        var digits: [UInt8] = []
        var position = start
        while position < utf8.count {
            let byte = utf8[position]
            position += 1
            if byte == UInt8(ascii: "-") { continue }
            guard let nibble = hexNibble(byte) else { return nil }
            digits.append(nibble)
        }
        guard digits.count == 4 || digits.count == 32 else { return nil }
        var parsed: [UInt8] = []
        parsed.reserveCapacity(digits.count / 2)
        var digitIndex = 0
        while digitIndex < digits.count {
            parsed.append((digits[digitIndex] << 4) | digits[digitIndex + 1])
            digitIndex += 2
        }
        self.bytes = parsed
    }

    /// The canonical string form of the UUID (uppercase hexadecimal).
    ///
    /// 16-bit UUIDs are rendered as four hex digits (`"180F"`); 128-bit UUIDs
    /// use the standard 8-4-4-4-12 dashed form
    /// (`"6E400001-B5A3-F393-E0A9-E50E24DCCA9E"`).
    public var uuidString: String {
        if bytes.count == 2 {
            var output: [UInt8] = []
            output.reserveCapacity(4)
            appendHex(bytes[0], to: &output)
            appendHex(bytes[1], to: &output)
            return String(decoding: output, as: UTF8.self)
        }
        var output: [UInt8] = []
        output.reserveCapacity(36)
        for (index, byte) in bytes.enumerated() {
            if index == 4 || index == 6 || index == 8 || index == 10 {
                output.append(UInt8(ascii: "-"))
            }
            appendHex(byte, to: &output)
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// The Battery Service UUID (`0x180F`).
    public static let batteryService = BluetoothUUID(value: 0x180F)

    /// The UUID bytes in Bluetooth over-the-air (little-endian) order.
    ///
    /// 16-bit values are little-endian two-byte values; 128-bit UUIDs are
    /// reversed from canonical display order.
    var wireBytes: [UInt8] {
        if bytes.count == 2 {
            return [bytes[1], bytes[0]]
        }
        var reversed: [UInt8] = []
        reversed.reserveCapacity(bytes.count)
        var index = bytes.count
        while index > 0 {
            index -= 1
            reversed.append(bytes[index])
        }
        return reversed
    }

    /// The UUID expanded to a 128-bit UUID in wire order.
    ///
    /// Bluedroid's advertising-data API accepts only 128-bit service UUIDs;
    /// 16-bit UUIDs are expanded with the Bluetooth Base UUID
    /// (`0000xxxx-0000-1000-8000-00805F9B34FB`).
    var wireBaseUUIDBytes: [UInt8] {
        if bytes.count == 16 {
            return wireBytes
        }
        return [
            0xFB, 0x34, 0x9B, 0x5F, 0x80, 0x00, 0x00, 0x80,
            0x00, 0x10, 0x00, 0x00, bytes[1], bytes[0], 0x00, 0x00,
        ]
    }
}

/// Converts one ASCII hexadecimal character into its 4-bit value.
private func hexNibble(_ byte: UInt8) -> UInt8? {
    if byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") {
        return byte - UInt8(ascii: "0")
    }
    if byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f") {
        return byte - UInt8(ascii: "a") + 10
    }
    if byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F") {
        return byte - UInt8(ascii: "A") + 10
    }
    return nil
}

/// Appends two uppercase ASCII hexadecimal digits for `byte`.
private func appendHex(_ byte: UInt8, to output: inout [UInt8]) {
    let high = byte >> 4
    let low = byte & 0x0F
    output.append(high < 10 ? UInt8(ascii: "0") + high : UInt8(ascii: "A") + high - 10)
    output.append(low < 10 ? UInt8(ascii: "0") + low : UInt8(ascii: "A") + low - 10)
}
