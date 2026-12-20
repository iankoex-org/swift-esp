//
//  EspError.swift
//  ESPCore
//

import CESPIDF
import CESPShims

/// An ESP-IDF error code thrown when an `esp_err_t` call fails.
public struct EspError: Error, Sendable {
    /// The raw `esp_err_t` value (`Int32` in ESP-IDF v6).
    public let code: Int32

    public init(code: Int32) {
        self.code = code
    }

    /// Well-known ESP-IDF error codes (subset; see `esp_err.h`).
    public static let ok = EspError(code: 0)
    public static let fail = EspError(code: 1)
    public static let noMem = EspError(code: 0x101)
    public static let invalidArg = EspError(code: 0x102)
    public static let invalidState = EspError(code: 0x103)
    public static let timeout = EspError(code: 0x107)
    public static let notFound = EspError(code: 0x105)

    /// Returns true when this code is `ESP_OK`.
    public var isOK: Bool { code == 0 }

    /// Human-readable name from ESP-IDF's authoritative error table.
    public var name: String {
        String(cString: esp_err_to_name(code))
    }
}

/// Runs a call returning `esp_err_t` and throws `EspError` on failure.
///
/// - Parameter body: A closure returning the raw `esp_err_t`.
@discardableResult
public func espCall(_ body: () -> esp_err_t) throws -> esp_err_t {
    let code = body()
    guard code == 0 else { throw EspError(code: code) }
    return code
}
