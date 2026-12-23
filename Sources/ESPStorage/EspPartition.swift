//
//  EspPartition.swift
//  ESPStorage
//
//  Ergonomic wrappers over the flash partition API (`esp_partition.h`).
//

import CESPIDF
import ESPCore

/// Kind of flash partition.
public enum PartitionType: Sendable {
    /// Application partition.
    case application
    /// Data partition.
    case data
    /// Partition type not recognised by this SDK version.
    ///
    /// Searching for `.unknown` never matches a partition; use `.application`
    /// or `.data` for lookups.
    case unknown

    /// Raw ESP-IDF value used in searches; nil for `.unknown`.
    var cValue: esp_partition_type_t? {
        switch self {
        case .application: return ESP_PARTITION_TYPE_APP
        case .data: return ESP_PARTITION_TYPE_DATA
        case .unknown: return nil
        }
    }

    /// ESP-IDF style type name, matching upstream example output.
    public var name: String {
        switch self {
        case .application: return "ESP_PARTITION_TYPE_APP"
        case .data: return "ESP_PARTITION_TYPE_DATA"
        case .unknown: return "UNKNOWN_PARTITION_TYPE"
        }
    }

    init(cValue: esp_partition_type_t) {
        switch cValue {
        case ESP_PARTITION_TYPE_APP: self = .application
        case ESP_PARTITION_TYPE_DATA: self = .data
        default: self = .unknown
        }
    }
}

/// Subtype of a flash partition used for matching in searches.
public enum PartitionSubtype: Sendable {
    /// Match any subtype.
    case any
    /// Factory application partition.
    case factoryApp
    /// PHY calibration data partition.
    case phyInit
    /// NVS data partition.
    case nvs
    /// FAT filesystem partition.
    case fat
    /// SPIFFS filesystem partition.
    case spiffs
    /// LittleFS filesystem partition.
    case littlefs
    /// Unspecified data partition.
    case undefined
    /// Subtype not recognised by this SDK version.
    ///
    /// Searching for `.unknown` never matches a partition (it is deliberately
    /// not mapped to `ESP_PARTITION_SUBTYPE_ANY` or
    /// `ESP_PARTITION_SUBTYPE_DATA_UNDEFINED`).
    case unknown

    /// Raw ESP-IDF value used in searches; nil for `.unknown`.
    var cValue: esp_partition_subtype_t? {
        switch self {
        case .any: return ESP_PARTITION_SUBTYPE_ANY
        case .factoryApp: return ESP_PARTITION_SUBTYPE_APP_FACTORY
        case .phyInit: return ESP_PARTITION_SUBTYPE_DATA_PHY
        case .nvs: return ESP_PARTITION_SUBTYPE_DATA_NVS
        case .fat: return ESP_PARTITION_SUBTYPE_DATA_FAT
        case .spiffs: return ESP_PARTITION_SUBTYPE_DATA_SPIFFS
        case .littlefs: return ESP_PARTITION_SUBTYPE_DATA_LITTLEFS
        case .undefined: return ESP_PARTITION_SUBTYPE_DATA_UNDEFINED
        case .unknown: return nil
        }
    }

    init(cValue: esp_partition_subtype_t) {
        switch cValue {
        case ESP_PARTITION_SUBTYPE_APP_FACTORY: self = .factoryApp
        case ESP_PARTITION_SUBTYPE_DATA_PHY: self = .phyInit
        case ESP_PARTITION_SUBTYPE_DATA_NVS: self = .nvs
        case ESP_PARTITION_SUBTYPE_DATA_FAT: self = .fat
        case ESP_PARTITION_SUBTYPE_DATA_SPIFFS: self = .spiffs
        case ESP_PARTITION_SUBTYPE_DATA_LITTLEFS: self = .littlefs
        case ESP_PARTITION_SUBTYPE_DATA_UNDEFINED: self = .undefined
        default: self = .unknown
        }
    }

    /// ESP-IDF style subtype name, matching upstream example output.
    public var name: String {
        switch self {
        case .any: return "ESP_PARTITION_SUBTYPE_ANY"
        case .factoryApp: return "ESP_PARTITION_SUBTYPE_APP_FACTORY"
        case .phyInit: return "ESP_PARTITION_SUBTYPE_DATA_PHY"
        case .nvs: return "ESP_PARTITION_SUBTYPE_DATA_NVS"
        case .fat: return "ESP_PARTITION_SUBTYPE_DATA_FAT"
        case .spiffs: return "ESP_PARTITION_SUBTYPE_DATA_SPIFFS"
        case .littlefs: return "ESP_PARTITION_SUBTYPE_DATA_LITTLEFS"
        case .undefined: return "ESP_PARTITION_SUBTYPE_DATA_UNDEFINED"
        case .unknown: return "UNKNOWN_PARTITION_SUBTYPE"
        }
    }
}

/// Ergonomic wrappers over flash-partition discovery and mapping.
public enum EspPartition {
    /// Finds a data partition by label.
    ///
    /// - Throws: `EspError.notFound` when no data partition with the label
    ///   exists (check the project's partition table).
    public static func find(_ label: String) throws -> EspPartitionInfo {
        // find_first_err instead of find_first: the latter collapses every
        // failure (load errors included) into a NULL return.
        var raw: UnsafePointer<esp_partition_t>?
        try espCall {
            esp_partition_find_first_err(
                ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_ANY, label, &raw
            )
        }
        guard let raw else {
            throw EspError(code: ESP_ERR_NOT_FOUND)
        }
        return EspPartitionInfo(raw: raw)
    }

    /// Finds the first partition matching type, subtype and optional label.
    ///
    /// - Returns: The first match, or nil when no partition matches or when
    ///   `type`/`subtype` is `.unknown`.
    /// - Throws: `EspError` on partition-table load failures.
    public static func findFirst(
        type: PartitionType, subtype: PartitionSubtype = .any, label: String? = nil
    ) throws(EspError) -> EspPartitionInfo? {
        guard let typeValue = type.cValue, let subtypeValue = subtype.cValue else { return nil }
        var raw: UnsafePointer<esp_partition_t>?
        let code = esp_partition_find_first_err(typeValue, subtypeValue, label, &raw)
        if code == ESP_ERR_NOT_FOUND { return nil }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        guard let raw else { return nil }
        return EspPartitionInfo(raw: raw)
    }

    /// Finds every partition matching type, subtype and optional label.
    ///
    /// - Returns: Matching partitions in partition-table order; empty when
    ///   `type`/`subtype` is `.unknown`.
    /// - Throws: `EspError` never in practice; kept typed for future checks.
    public static func findAll(
        type: PartitionType, subtype: PartitionSubtype = .any, label: String? = nil
    ) throws(EspError) -> [EspPartitionInfo] {
        guard let typeValue = type.cValue, let subtypeValue = subtype.cValue else { return [] }
        var iterator: esp_partition_iterator_t? = esp_partition_find(typeValue, subtypeValue, label)
        guard iterator != nil else { return [] }
        defer { esp_partition_iterator_release(iterator) }
        var result: [EspPartitionInfo] = []
        while let current = iterator {
            if let part = esp_partition_get(current) {
                result.append(EspPartitionInfo(raw: part))
            }
            iterator = esp_partition_next(current)
        }
        return result
    }

    /// Size in bytes of one flash erase sector on the main flash chip.
    public static var flashSectorSize: UInt32 {
        esp_partition_get_main_flash_sector_size()
    }
}

/// A partition located via `EspPartition.find`. Owns no resources.
public struct EspPartitionInfo {
    let raw: UnsafePointer<esp_partition_t>

    init(raw: UnsafePointer<esp_partition_t>) {
        self.raw = raw
    }

    /// The partition label from the partition table.
    public var label: String {
        let bytes = withUnsafeBytes(of: raw.pointee.label) { raw -> [UInt8] in
            let typed = raw.bindMemory(to: UInt8.self)
            let end = typed.firstIndex(of: 0) ?? typed.count
            return Array(typed[0..<end])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Partition size in bytes.
    public var size: UInt32 {
        raw.pointee.size
    }

    /// Base address of the partition in flash.
    public var address: UInt32 {
        raw.pointee.address
    }

    /// Partition kind. Unrecognised partition types map to `.unknown`.
    public var type: PartitionType {
        PartitionType(cValue: raw.pointee.type)
    }

    /// Partition subtype. Unrecognised subtypes map to `.unknown`.
    public var subtype: PartitionSubtype {
        PartitionSubtype(cValue: raw.pointee.subtype)
    }

    /// Erase alignment in bytes.
    public var eraseSize: UInt32 {
        raw.pointee.erase_size
    }
}

/// A read-only mapping of partition bytes into the address space, created by
/// `EspPartitionInfo.mapReadOnly()`. The mapping is released on deinit.
///
/// The mapped pages live in the flash cache: reading them never copies data
/// into RAM, so a mapping can be far larger than available memory.
public final class EspPartitionMapping {
    /// The mapped partition bytes, valid for the lifetime of this value.
    /// Kept private: no raw pointer escapes through the public API.
    private let bytes: UnsafeBufferPointer<UInt8>

    private let handle: esp_partition_mmap_handle_t

    init(bytes: UnsafeBufferPointer<UInt8>, handle: esp_partition_mmap_handle_t) {
        self.bytes = bytes
        self.handle = handle
    }

    deinit {
        esp_partition_munmap(handle)
    }

    /// Number of mapped bytes.
    public var count: Int {
        bytes.count
    }

    /// Numeric address of the mapping in the data address space (the value
    /// upstream prints with `%08x`), or 0 for an empty mapping. This is an
    /// address value, not a pointer; read mapped bytes with `read(offset:length:)`.
    public var baseAddress: UInt32 {
        guard let base = bytes.baseAddress else { return 0 }
        return UInt32(UInt(bitPattern: base))
    }

    /// Copies mapped bytes in the given range into a fresh buffer.
    ///
    /// - Parameters:
    ///   - offset: Byte offset from the mapping start; negative values clamp to 0.
    ///   - length: Number of bytes to copy; non-positive values return an empty array.
    /// - Returns: The copied bytes, clamped to the mapping bounds.
    public func read(offset: Int = 0, length: Int) -> [UInt8] {
        guard length > 0, count > 0 else { return [] }
        let start = min(max(offset, 0), count)
        let available = count - start
        let end = start + min(length, available)
        return Array(bytes[start..<end])
    }
}
extension EspPartitionInfo {
    /// Maps a slice of the partition read-only into the address space.
    ///
    /// Bounds are validated before calling ESP-IDF: a negative offset or
    /// length, an offset past the end of the partition, a range extending past
    /// the partition end, or a zero-length mapping throws
    /// `EspError.invalidArg`.
    ///
    /// - Throws: `EspError.invalidArg` for an out-of-range or empty range;
    ///   `EspError` when the MMU cannot satisfy the mapping.
    /// - Parameters:
    ///   - offset: Byte offset from the partition start, `0...size`.
    ///   - length: Byte count to map (must be greater than zero). Defaults to
    ///     the rest of the partition from `offset`. Prefer mapping only what
    ///     is used: the MMU's data window is small (a few MB), and mapping
    ///     beyond it fails with `EspError.notFound`.
    public func mapReadOnly(offset: Int = 0, length: Int? = nil) throws(EspError) -> EspPartitionMapping {
        guard let totalSize = Int(exactly: size) else { throw EspError.invalidArg }
        guard offset >= 0, offset <= totalSize else { throw EspError.invalidArg }
        let requested = length ?? (totalSize - offset)
        guard requested > 0, requested <= totalSize - offset else { throw EspError.invalidArg }
        var mapped: UnsafeRawPointer?
        var handle: esp_partition_mmap_handle_t = 0
        let code = esp_partition_mmap(raw, offset, requested, ESP_PARTITION_MMAP_DATA, &mapped, &handle)
        guard code == EspError.ok.code else { throw EspError(code: code) }
        guard let base = mapped else {
            throw EspError(code: ESP_FAIL)
        }
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        return EspPartitionMapping(
            bytes: UnsafeBufferPointer(start: pointer, count: requested),
            handle: handle
        )
    }

    /// Maps the whole partition read-only into the address space.
    ///
    /// Prefer `mapReadOnly(offset:length:)` for partitions larger than the
    /// MMU's data window.
    public func mapReadOnly() throws(EspError) -> EspPartitionMapping {
        try mapReadOnly(offset: 0, length: nil)
    }

    /// Reads bytes at `offset` into a fresh buffer.
    ///
    /// Bounds are validated before calling ESP-IDF. A zero-length read at a
    /// valid offset (`0...size`) returns an empty array. Negative values,
    /// offsets past the partition end, or ranges extending past the partition
    /// end throw `EspError.invalidArg`.
    ///
    /// - Parameters:
    ///   - offset: Byte offset from the partition start, `0...size`.
    ///   - length: Number of bytes to read, `0...(size - offset)`.
    /// - Throws: `EspError.invalidArg` for out-of-range values, or `EspError`
    ///   on flash failures.
    public func read(offset: Int = 0, length: Int) throws(EspError) -> [UInt8] {
        guard let totalSize = Int(exactly: size), offset >= 0, length >= 0 else {
            throw EspError.invalidArg
        }
        guard offset <= totalSize, length <= totalSize - offset else { throw EspError.invalidArg }
        if length == 0 { return [] }
        var buffer = [UInt8](repeating: 0, count: length)
        let code = buffer.withUnsafeMutableBufferPointer { ptr in
            esp_partition_read(raw, offset, ptr.baseAddress, length)
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return buffer
    }

    /// Writes bytes at `offset`. The target range must already be erased.
    ///
    /// Bounds are validated before calling ESP-IDF. Writing an empty array at
    /// a valid offset (`0...size`) is a no-op; negative offsets, offsets past
    /// the partition end, or data extending past the partition end throw
    /// `EspError.invalidArg`.
    ///
    /// - Throws: `EspError.invalidArg` for out-of-range values, or `EspError`
    ///   on alignment or flash failures.
    public func write(offset: Int = 0, bytes: [UInt8]) throws(EspError) {
        guard let totalSize = Int(exactly: size), offset >= 0 else { throw EspError.invalidArg }
        guard offset <= totalSize, bytes.count <= totalSize - offset else { throw EspError.invalidArg }
        if bytes.isEmpty { return }
        let code = bytes.withUnsafeBufferPointer { ptr in
            esp_partition_write(raw, offset, ptr.baseAddress, bytes.count)
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Erases a range. Both values must be multiples of `eraseSize`.
    ///
    /// - Parameters:
    ///   - offset: Byte offset from the partition start.
    ///   - length: Number of bytes to erase.
    /// - Throws: `EspError` on alignment or flash failures.
    public func eraseRange(offset: Int = 0, length: Int) throws(EspError) {
        guard let totalSize = Int(exactly: size), offset >= 0, length >= 0 else {
            throw EspError.invalidArg
        }
        guard offset <= totalSize, length <= totalSize - offset else { throw EspError.invalidArg }
        if length == 0 { return }
        let code = esp_partition_erase_range(raw, offset, length)
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Erases the whole partition.
    ///
    /// - Throws: `EspError` on flash failures.
    public func eraseAll() throws(EspError) {
        guard let totalSize = Int(exactly: size) else { throw EspError.invalidArg }
        try eraseRange(offset: 0, length: totalSize)
    }
}
