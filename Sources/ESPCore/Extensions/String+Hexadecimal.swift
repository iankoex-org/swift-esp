import Swift

extension String {
    /// Creates a string containing the lowercase hexadecimal representation of
    /// `bytes`, with two characters per byte and no separators.
    ///
    /// - Parameter bytes: The bytes to format, for example a received payload.
    public init(hexadecimalBytes bytes: [UInt8]) {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            let high = byte >> 4
            let low = byte & 0x0F
            output.append(high < 10 ? UInt8(ascii: "0") + high : UInt8(ascii: "a") + high - 10)
            output.append(low < 10 ? UInt8(ascii: "0") + low : UInt8(ascii: "a") + low - 10)
        }
        self = String(decoding: output, as: UTF8.self)
    }

    /// Creates a string containing the hexadecimal representation of `value`.
    ///
    /// The output contains only hexadecimal digits unless `prefixed` is true,
    /// in which case it starts with `"0x"` (or `"0X"` when `uppercase` is
    /// true), matching C's `0x%x`-style formatting.
    ///
    /// - Parameters:
    ///   - value: The value to format.
    ///   - uppercase: Whether to use `A`–`F` instead of `a`–`f`.
    ///   - minimumDigits: Minimum number of hexadecimal digits; shorter values
    ///     are zero-padded on the left. Negative values are treated as zero.
    ///   - prefixed: Whether to prepend the `"0x"`/`"0X"` base prefix.
    public init(
        hexadecimalValue value: UInt32,
        uppercase: Bool = false,
        minimumDigits: Int = 0,
        prefixed: Bool = false
    ) {
        let digitBase = UInt8(ascii: uppercase ? "A" : "a")
        var digits: [UInt8] = []
        var remaining = value
        repeat {
            let nibble = UInt8(remaining & 0xF)
            digits.append(
                nibble < 10
                    ? UInt8(ascii: "0") + nibble
                    : digitBase + nibble - 10
            )
            remaining >>= 4
        } while remaining > 0

        let padding = minimumDigits > digits.count ? minimumDigits - digits.count : 0
        var output: [UInt8] = []
        output.reserveCapacity(padding + digits.count + (prefixed ? 2 : 0))
        if prefixed {
            output.append(UInt8(ascii: "0"))
            output.append(UInt8(ascii: uppercase ? "X" : "x"))
        }
        for _ in 0..<padding {
            output.append(UInt8(ascii: "0"))
        }
        output.append(contentsOf: digits.reversed())
        self = String(decoding: output, as: UTF8.self)
    }
}
