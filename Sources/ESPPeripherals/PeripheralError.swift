/// Errors thrown by the high-level peripheral APIs in `ESPPeripherals`.
///
/// Driver failures are thrown as `EspError`; `PeripheralError` covers argument
/// validation and object-lifetime mistakes that ESP-IDF does not report.
public enum PeripheralError: Error, Sendable, Equatable {
    /// The requested pin number is negative or cannot be used for this
    /// peripheral.
    case invalidPin(Int)

    /// The peripheral has been stopped and can no longer be used.
    case stopped
}
