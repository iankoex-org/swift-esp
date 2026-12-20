//
//  Nvs.swift
//  ESPStorage
//

import CESPIDF
import CESPShims
import ESPCore

/// Ergonomic wrappers over the non-volatile-storage flash API
/// (`nvs_flash.h`).
public enum Nvs {
    /// Initializes the default NVS partition.
    ///
    /// If the partition contains an incompatible layout, the partition is
    /// erased and re-initialized, mirroring the common ESP-IDF pattern.
    ///
    /// - Throws: `EspError` if the partition cannot be erased or initialized.
    public static func initialize() throws(EspError) {
        let code = nvs_flash_init()
        guard code == EspError.ok.code else {
            if code == ESP_ERR_NVS_NO_FREE_PAGES || code == ESP_ERR_NVS_NEW_VERSION_FOUND {
                let eraseCode = nvs_flash_erase()
                guard eraseCode == EspError.ok.code else {
                    throw EspError(code: eraseCode)
                }
                let reinitCode = nvs_flash_init()
                guard reinitCode == EspError.ok.code else {
                    throw EspError(code: reinitCode)
                }
                return
            }
            throw EspError(code: code)
        }
    }

    /// Deinitializes the default NVS partition.
    ///
    /// A partition that is already deinitialized is treated as success.
    ///
    /// - Throws: `EspError` if the NVS storage cannot be deinitialized.
    public static func deinitialize() throws(EspError) {
        let code = nvs_flash_deinit()
        guard code == EspError.ok.code || code == ESP_ERR_NVS_NOT_INITIALIZED else {
            throw EspError(code: code)
        }
    }

    /// Opens a namespace for reading and writing.
    public static func open(_ namespace: String) throws -> NvsHandle {
        var handle: nvs_handle_t = 0
        try espCall { nvs_open(namespace, NVS_READWRITE, &handle) }
        return NvsHandle(handle: handle)
    }
}

/// A live NVS namespace handle. Changes are written on `commit()`.
public struct NvsHandle: ~Copyable {
    private let handle: nvs_handle_t

    init(handle: nvs_handle_t) {
        self.handle = handle
    }

    deinit {
        nvs_close(handle)
    }

    /// Stores a UTF-8 string value.
    public mutating func set(_ key: String, to value: String) throws {
        try espCall { nvs_set_str(handle, key, value) }
    }

    /// Stores an integer value.
    public mutating func set(_ key: String, to value: Int32) throws {
        try espCall { nvs_set_i32(handle, key, value) }
    }

    /// Reads a string value; returns nil only when the key does not exist.
    /// Other NVS errors are thrown.
    public func string(_ key: String) throws -> String? {
        var length: UInt = 0
        let sizeCode = nvs_get_str(handle, key, nil, &length)
        if sizeCode == ESP_ERR_NVS_NOT_FOUND { return nil }
        try espCall { sizeCode }
        var buffer = [UInt8](repeating: 0, count: Int(length))
        let code = nvs_get_str(handle, key, &buffer, &length)
        try espCall { code }
        if buffer.last == 0 { buffer.removeLast() }
        return String(decoding: buffer, as: UTF8.self)
    }

    /// Reads an integer value; returns nil only when the key does not exist.
    /// Other NVS errors are thrown.
    public func int32(_ key: String) throws -> Int32? {
        var value: Int32 = 0
        let code = nvs_get_i32(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        try espCall { code }
        return value
    }

    /// Persists pending changes.
    public func commit() throws {
        try espCall { nvs_commit(handle) }
    }
}
