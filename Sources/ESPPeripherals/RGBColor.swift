/// A 24-bit RGB color for an addressable LED.
///
/// Each component is an 8-bit value where `0` is off and `255` is full
/// brightness. `RGBColor` is independent of the LED wire format;
/// `AddressableLED` converts it to the green-red-blue byte order expected by
/// WS2812-compatible LEDs.
public struct RGBColor: Equatable, Sendable {
    /// The red component, from `0` (off) to `255` (full brightness).
    public var red: UInt8

    /// The green component, from `0` (off) to `255` (full brightness).
    public var green: UInt8

    /// The blue component, from `0` (off) to `255` (full brightness).
    public var blue: UInt8

    /// Creates a color from its red, green and blue components.
    ///
    /// - Parameters:
    ///   - red: Red component, `0` (off) to `255` (full brightness).
    ///   - green: Green component, `0` (off) to `255` (full brightness).
    ///   - blue: Blue component, `0` (off) to `255` (full brightness).
    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// All components off (black).
    public static let off = RGBColor(red: 0, green: 0, blue: 0)

    /// All components at full brightness (white).
    public static let white = RGBColor(red: 255, green: 255, blue: 255)
}
