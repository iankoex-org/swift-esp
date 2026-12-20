//
//  EspPartition.swift
//  ESPStorage
//
//  Ergonomic wrappers over the flash partition API (`esp_partition.h`).
//

import CESPIDF
import ESPCore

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
}

/// A read-only mapping of partition bytes into the address space, created by
/// `EspPartitionInfo.mapReadOnly()`. The mapping is released on deinit.
///
/// The mapped pages live in the flash cache: reading them never copies data
/// into RAM, so a mapping can be far larger than available memory.
public final class EspPartitionMapping {
    /// The mapped partition bytes, valid for the lifetime of this value.
    public let bytes: UnsafeBufferPointer<UInt8>

    private let handle: esp_partition_mmap_handle_t

    init(bytes: UnsafeBufferPointer<UInt8>, handle: esp_partition_mmap_handle_t) {
        self.bytes = bytes
        self.handle = handle
    }

    deinit {
        esp_partition_munmap(handle)
    }
}
extension EspPartitionInfo {
    /// Maps a slice of the partition read-only into the address space.
    ///
    /// - Throws: `EspError` when the MMU cannot satisfy the mapping.
    /// - Parameters:
    ///   - offset: Byte offset from the partition start.
    ///   - length: Byte count to map. Defaults to the whole partition, but
    ///     prefer mapping only what is used: the MMU's data window is small
    ///     (a few MB), and mapping beyond it fails with `EspError.notFound`.
    public func mapReadOnly(offset: Int = 0, length: Int? = nil) throws -> EspPartitionMapping {
        let mappedLength = min(length ?? Int(size), Int(size) - offset)
        var mapped: UnsafeRawPointer?
        var handle: esp_partition_mmap_handle_t = 0
        try espCall {
            esp_partition_mmap(
                raw,
                offset,
                mappedLength,
                ESP_PARTITION_MMAP_DATA,
                &mapped,
                &handle
            )
        }
        guard let base = mapped else {
            throw EspError(code: ESP_FAIL)
        }
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        return EspPartitionMapping(
            bytes: UnsafeBufferPointer(start: pointer, count: mappedLength),
            handle: handle
        )
    }

    /// Maps the whole partition read-only into the address space.
    ///
    /// Prefer `mapReadOnly(offset:length:)` for partitions larger than the
    /// MMU's data window.
    public func mapReadOnly() throws -> EspPartitionMapping {
        try mapReadOnly(offset: 0, length: nil)
    }
}
