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
    public static func open(_ namespace: String) throws(EspError) -> NvsHandle {
        var handle: nvs_handle_t = 0
        let code = nvs_open(namespace, NVS_READWRITE, &handle)
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return NvsHandle(handle: handle)
    }

    /// Opens a namespace in a named partition.
    ///
    /// - Parameters:
    ///   - namespace: The namespace to open.
    ///   - partition: Partition label; defaults to the default NVS partition.
    ///   - readOnly: When true the handle cannot modify entries.
    /// - Throws: `EspError` if the partition is not found or cannot be opened.
    public static func open(
        _ namespace: String, in partition: String = "nvs", readOnly: Bool = false
    ) throws(EspError) -> NvsHandle {
        var handle: nvs_handle_t = 0
        let mode = readOnly ? NVS_READONLY : NVS_READWRITE
        let code = nvs_open_from_partition(partition, namespace, mode, &handle)
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return NvsHandle(handle: handle)
    }

    /// Erases the whole default NVS partition.
    ///
    /// Existing handles become invalid; call `initialize()` afterwards.
    ///
    /// - Throws: `EspError` if the partition cannot be erased.
    public static func erase() throws(EspError) {
        let code = nvs_flash_erase()
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Erases a named NVS partition.
    ///
    /// - Throws: `EspError` if the partition cannot be erased.
    public static func erasePartition(_ partition: String) throws(EspError) {
        let code = nvs_flash_erase_partition(partition)
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Returns usage statistics for a partition.
    ///
    /// - Parameter partition: Partition label; defaults to the default NVS partition.
    /// - Throws: `EspError` if the partition is not initialized.
    public static func statistics(partition: String = "nvs") throws(EspError) -> NvsStatistics {
        var stats = nvs_stats_t()
        let code = nvs_get_stats(partition, &stats)
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return NvsStatistics(
            usedEntries: Int(stats.used_entries),
            freeEntries: Int(stats.free_entries),
            availableEntries: Int(stats.available_entries),
            totalEntries: Int(stats.total_entries),
            namespaceCount: Int(stats.namespace_count)
        )
    }

    /// Enumerates stored entries matching the given partition, namespace and type.
    ///
    /// - Parameters:
    ///   - partition: Partition label; defaults to the default NVS partition.
    ///   - namespace: When non-nil, only entries in this namespace are returned.
    ///   - type: Value type to match, or `.any` for every type.
    /// - Returns: Entry snapshots in storage order; empty when nothing matches.
    /// - Throws: `EspError` on storage failures other than "not found".
    public static func entries(
        partition: String = "nvs",
        namespace: String? = nil,
        type: NvsValueType = .any
    ) throws(EspError) -> [NvsEntryInfo] {
        var iterator: nvs_iterator_t? = nil
        let findCode = nvs_entry_find(partition, namespace, type.cValue, &iterator)
        if findCode == ESP_ERR_NVS_NOT_FOUND { return [] }
        guard findCode == EspError.ok.code else { throw EspError(code: findCode) }
        guard let iterator else { return [] }
        var current: nvs_iterator_t? = iterator
        // `nvs_entry_next` consumes and releases the current iterator itself,
        // then sets `current` to the next entry or to nil on
        // `ESP_ERR_NVS_NOT_FOUND`. The deferred release below therefore runs
        // only when `current` is still non-nil: if this function throws before
        // the final `nvs_entry_next` (for example from `nvs_entry_info`), or
        // in any future early return. On normal completion `current` is nil, so
        // there is no double release.
        defer { if let c = current { nvs_release_iterator(c) } }

        var result: [NvsEntryInfo] = []
        while true {
            var info = nvs_entry_info_t()
            let infoCode = nvs_entry_info(current!, &info)
            guard infoCode == EspError.ok.code else { throw EspError(code: infoCode) }
            result.append(
                NvsEntryInfo(
                    namespace: fixedName(info.namespace_name),
                    key: fixedName(info.key),
                    type: NvsValueType(rawValue: info.type.rawValue) ?? .unknown
                )
            )
            let nextCode = nvs_entry_next(&current)
            if nextCode == ESP_ERR_NVS_NOT_FOUND { break }
            guard nextCode == EspError.ok.code else { throw EspError(code: nextCode) }
        }
        return result
    }

    private static func fixedName<T>(_ value: T) -> String {
        let values = withUnsafeBytes(of: value) { raw -> [UInt8] in
            let typed = raw.bindMemory(to: UInt8.self)
            let end = typed.firstIndex(of: 0) ?? typed.count
            return Array(typed[0..<end])
        }
        return String(decoding: values, as: UTF8.self)
    }
}

/// A live NVS namespace handle. Changes are written on `commit()`, and the
/// handle is closed when it is destroyed.
///
/// Ownership and threading: `NvsHandle` is non-copyable (`~Copyable`) so
/// passing it to another function consumes it, and it is deliberately not
/// `Sendable`: use a handle from one task at a time. NVS serializes access
/// internally, but the Swift wrapper adds no synchronization of its own. Pass
/// a handle between tasks only with external synchronization, or open a new
/// handle per task.
public struct NvsHandle: ~Copyable {
    private let handle: nvs_handle_t

    init(handle: nvs_handle_t) {
        self.handle = handle
    }

    deinit {
        nvs_close(handle)
    }

    /// Stores a UTF-8 string value.
    public mutating func set(_ key: String, to value: String) throws(EspError) {
        let c = nvs_set_str(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores an integer value.
    public mutating func set(_ key: String, to value: Int32) throws(EspError) {
        let c = nvs_set_i32(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Reads a string value; returns nil only when the key does not exist.
    /// Other NVS errors are thrown.
    public func string(_ key: String) throws(EspError) -> String? {
        var length: UInt = 0
        let sizeCode = nvs_get_str(handle, key, nil, &length)
        if sizeCode == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard sizeCode == EspError.ok.code else { throw EspError(code: sizeCode) }
        var buffer = [UInt8](repeating: 0, count: Int(length))
        let code = nvs_get_str(handle, key, &buffer, &length)
        guard code == EspError.ok.code else { throw EspError(code: code) }
        if buffer.last == 0 { buffer.removeLast() }
        return String(decoding: buffer, as: UTF8.self)
    }

    /// Reads an integer value; returns nil only when the key does not exist.
    /// Other NVS errors are thrown.
    public func int32(_ key: String) throws(EspError) -> Int32? {
        var value: Int32 = 0
        let code = nvs_get_i32(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Persists pending changes.
    public func commit() throws(EspError) {
        let c = nvs_commit(handle); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores an 8-bit integer value.
    public mutating func set(_ key: String, to value: Int8) throws(EspError) {
        let c = nvs_set_i8(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores an 8-bit unsigned integer value.
    public mutating func set(_ key: String, to value: UInt8) throws(EspError) {
        let c = nvs_set_u8(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores a 16-bit integer value.
    public mutating func set(_ key: String, to value: Int16) throws(EspError) {
        let c = nvs_set_i16(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores a 16-bit unsigned integer value.
    public mutating func set(_ key: String, to value: UInt16) throws(EspError) {
        let c = nvs_set_u16(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores a 32-bit unsigned integer value.
    public mutating func set(_ key: String, to value: UInt32) throws(EspError) {
        let c = nvs_set_u32(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores a 64-bit integer value.
    public mutating func set(_ key: String, to value: Int64) throws(EspError) {
        let c = nvs_set_i64(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores a 64-bit unsigned integer value.
    public mutating func set(_ key: String, to value: UInt64) throws(EspError) {
        let c = nvs_set_u64(handle, key, value); guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Stores a binary blob value.
    public mutating func set(_ key: String, blob bytes: [UInt8]) throws(EspError) {
        let c = bytes.withUnsafeBufferPointer { buffer in
            nvs_set_blob(handle, key, buffer.baseAddress, bytes.count)
        }
        guard c == EspError.ok.code else { throw EspError(code: c) }
    }

    /// Reads an 8-bit integer value; returns nil only when the key does not exist.
    public func int8(_ key: String) throws(EspError) -> Int8? {
        var value: Int8 = 0
        let code = nvs_get_i8(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Reads an 8-bit unsigned integer value; returns nil only when the key does not exist.
    public func uint8(_ key: String) throws(EspError) -> UInt8? {
        var value: UInt8 = 0
        let code = nvs_get_u8(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Reads a 16-bit integer value; returns nil only when the key does not exist.
    public func int16(_ key: String) throws(EspError) -> Int16? {
        var value: Int16 = 0
        let code = nvs_get_i16(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Reads a 16-bit unsigned integer value; returns nil only when the key does not exist.
    public func uint16(_ key: String) throws(EspError) -> UInt16? {
        var value: UInt16 = 0
        let code = nvs_get_u16(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Reads a 32-bit unsigned integer value; returns nil only when the key does not exist.
    public func uint32(_ key: String) throws(EspError) -> UInt32? {
        var value: UInt32 = 0
        let code = nvs_get_u32(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Reads a 64-bit integer value; returns nil only when the key does not exist.
    public func int64(_ key: String) throws(EspError) -> Int64? {
        var value: Int64 = 0
        let code = nvs_get_i64(handle, key, &value)
        if code == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return value
    }

    /// Reads a binary blob value; returns nil only when the key does not exist.
    public func blob(_ key: String) throws(EspError) -> [UInt8]? {
        var length: UInt = 0
        let sizeCode = nvs_get_blob(handle, key, nil, &length)
        if sizeCode == ESP_ERR_NVS_NOT_FOUND { return nil }
        guard sizeCode == EspError.ok.code else { throw EspError(code: sizeCode) }
        var buffer = [UInt8](repeating: 0, count: Int(length))
        let code = nvs_get_blob(handle, key, &buffer, &length)
        guard code == EspError.ok.code else { throw EspError(code: code) }
        if Int(length) < buffer.count {
            buffer.removeLast(buffer.count - Int(length))
        }
        return buffer
    }

    /// Erases a single key. Erasing a missing key is not an error.
    public mutating func erase(_ key: String) throws(EspError) {
        let code = nvs_erase_key(handle, key)
        if code == ESP_ERR_NVS_NOT_FOUND { return }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

}

/// A stored NVS value type.
public enum NvsValueType: UInt32, Sendable {
    case uint8 = 0x01
    case int8 = 0x11
    case uint16 = 0x02
    case int16 = 0x12
    case uint32 = 0x04
    case int32 = 0x14
    case uint64 = 0x08
    case int64 = 0x18
    case float = 0x24
    case double = 0x28
    case string = 0x21
    case blob = 0x42
    case any = 0xff
    case unknown = 0

    /// Short type name used by ESP-IDF tooling (`u8`, `i32`, `str`, ...).
    public var name: String {
        switch self {
        case .uint8: return "u8"
        case .int8: return "i8"
        case .uint16: return "u16"
        case .int16: return "i16"
        case .uint32: return "u32"
        case .int32: return "i32"
        case .uint64: return "u64"
        case .int64: return "i64"
        case .float: return "float"
        case .double: return "double"
        case .string: return "str"
        case .blob: return "blob"
        case .any: return "any"
        case .unknown: return "unknown"
        }
    }

    var cValue: nvs_type_t {
        nvs_type_t(rawValue: rawValue)
    }
}

/// Snapshot of one stored NVS entry returned by `Nvs.entries(...)`.
public struct NvsEntryInfo: Sendable {
    /// Namespace the entry belongs to.
    public let namespace: String
    /// Entry key.
    public let key: String
    /// Stored value type.
    public let type: NvsValueType

    public init(namespace: String, key: String, type: NvsValueType) {
        self.namespace = namespace
        self.key = key
        self.type = type
    }
}

/// Usage statistics for an NVS partition.
public struct NvsStatistics: Sendable {
    /// Entries in use, including one overhead entry per namespace.
    public let usedEntries: Int
    /// Free entries, including reserved entries.
    public let freeEntries: Int
    /// Entries available for user data.
    public let availableEntries: Int
    /// Total entries in the partition.
    public let totalEntries: Int
    /// Number of namespaces.
    public let namespaceCount: Int

    public init(
        usedEntries: Int, freeEntries: Int, availableEntries: Int,
        totalEntries: Int, namespaceCount: Int
    ) {
        self.usedEntries = usedEntries
        self.freeEntries = freeEntries
        self.availableEntries = availableEntries
        self.totalEntries = totalEntries
        self.namespaceCount = namespaceCount
    }
}
