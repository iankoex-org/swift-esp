/// An IPv4 address as four octets in network byte order.
///
/// ```swift
/// let address = IPv4Address("192.168.4.1")
/// logger.info("softAP IP: \(address?.text ?? "unknown")")
/// ```
public struct IPv4Address: Sendable, Equatable, Hashable {
    /// The four address octets in network byte order (for example
    /// `[192, 168, 4, 1]`).
    public let octets: [UInt8]

    /// Creates an address from four octets.
    ///
    /// - Parameter octets: Exactly four octets in network byte order.
    /// - Returns: `nil` when `octets` does not contain exactly four bytes.
    public init?(octets: [UInt8]) {
        guard octets.count == 4 else { return nil }
        self.octets = octets
    }

    /// Parses a dotted-decimal IPv4 address such as `"192.168.4.1"`.
    ///
    /// Each component must be a decimal number between 0 and 255 with no
    /// leading/trailing whitespace or empty components.
    ///
    /// - Parameter text: Dotted-decimal address text.
    /// - Returns: `nil` when `text` is not a valid IPv4 address.
    public init?(_ text: String) {
        var octets: [UInt8] = []
        var value = 0
        var digits = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: ".") {
                guard digits > 0 else { return nil }
                octets.append(UInt8(value))
                value = 0
                digits = 0
            } else if byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") {
                guard digits < 3 else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
                guard value <= 255 else { return nil }
                digits += 1
            } else {
                return nil
            }
        }
        guard digits > 0 else { return nil }
        octets.append(UInt8(value))
        guard octets.count == 4 else { return nil }
        self.octets = octets
    }

    /// The dotted-decimal text representation, for example `"192.168.4.1"`.
    public var text: String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(15)
        for (index, octet) in octets.enumerated() {
            if index > 0 {
                bytes.append(UInt8(ascii: "."))
            }
            if octet >= 100 {
                bytes.append(UInt8(ascii: "0") + octet / 100)
            }
            if octet >= 10 {
                bytes.append(UInt8(ascii: "0") + (octet / 10) % 10)
            }
            bytes.append(UInt8(ascii: "0") + octet % 10)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
