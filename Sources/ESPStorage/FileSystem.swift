//
//  FileSystem.swift
//  ESPStorage
//
//  High-level mounted-filesystem API over the VFS SPIFFS, LittleFS and FATFS
//  backends.
//

import CESPStorage
import ESPCore

/// Filesystem implementation mounted into the VFS.
///
/// Each backend is provided by an ESP-IDF component that the application must
/// link (and, because the `CESPStorage` shims reference them weakly, force-link
/// with `-Wl,--undefined=...` or equivalent): `spiffs` for `.spiffs`,
/// `joltwallet__littlefs` for `.littlefs`, and `fatfs` plus `wear_levelling`
/// for `.fat`. If the backend component is not linked, `mount` throws
/// `EspError.notSupported`.
public enum FileSystemKind: Sendable {
    /// SPIFFS partition (legacy; see the SPIFFS component notes).
    case spiffs
    /// LittleFS partition (power-fail resilient, built-in wear levelling).
    case littlefs
    /// FATFS partition. Mounts read/write through the wear-levelling library
    /// by default, or raw read-only when `readOnly` is requested.
    case fat
}

/// Space usage reported for a mounted filesystem.
public struct FileSystemInfo: Sendable {
    /// Total usable bytes in the filesystem.
    public let totalBytes: Int
    /// Bytes currently in use.
    public let usedBytes: Int
    /// Bytes still available.
    public let freeBytes: Int

    /// Creates a filesystem usage snapshot.
    public init(totalBytes: Int, usedBytes: Int, freeBytes: Int) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.freeBytes = freeBytes
    }
}

/// Timestamp attached to a filesystem entry.
public struct FileTimestamp: Sendable {
    /// Seconds since the Unix epoch, as reported by the filesystem.
    public let unixSeconds: Int64
    /// Calendar date formatted as `YYYY-MM-DD`.
    public let date: String
    /// Local-time text in the C `ctime` style, without the trailing newline.
    public let text: String

    /// Creates a filesystem timestamp.
    public init(unixSeconds: Int64, date: String, text: String) {
        self.unixSeconds = unixSeconds
        self.date = date
        self.text = text
    }
}

/// Metadata for a file or directory inside a mounted filesystem.
public struct FileMetadata: Sendable {
    /// Entry size in bytes (`0` for directories on FATFS).
    public let size: Int
    /// Whether the entry is a directory.
    public let isDirectory: Bool
    /// Last modification timestamp.
    public let modified: FileTimestamp

    /// Creates entry metadata.
    public init(size: Int, isDirectory: Bool, modified: FileTimestamp) {
        self.size = size
        self.isDirectory = isDirectory
        self.modified = modified
    }
}

/// One entry returned when listing a directory.
public struct DirectoryEntry: Sendable {
    /// Entry name relative to the listed directory.
    public let name: String
    /// Whether the entry is a directory.
    public let isDirectory: Bool

    /// Creates a directory entry.
    public init(name: String, isDirectory: Bool) {
        self.name = name
        self.isDirectory = isDirectory
    }
}

/// Geometry of a block device in a wear-levelled BDL stack.
public struct BlockDeviceGeometry: Sendable {
    /// Total addressable size in bytes.
    public let diskSize: UInt64
    /// Erase granularity in bytes.
    public let eraseSize: UInt32
    /// Minimum read granularity in bytes.
    public let readSize: UInt32
    /// Minimum write granularity in bytes.
    public let writeSize: UInt32

    /// Creates a geometry snapshot.
    public init(diskSize: UInt64, eraseSize: UInt32, readSize: UInt32, writeSize: UInt32) {
        self.diskSize = diskSize
        self.eraseSize = eraseSize
        self.readSize = readSize
        self.writeSize = writeSize
    }
}

/// A mounted filesystem.
///
/// The object owns the VFS mount registration. Call `unmount()` explicitly
/// (for example from a `defer`) or let `deinit` unmount it best-effort.
/// Paths passed to the file operations are relative to `mountPath`; leading
/// slashes are rejected. `FileSystem` is deliberately not `Sendable`: use it
/// from one task at a time.
public final class FileSystem {
    enum Backend {
        case spiffs(partition: String?)
        case littlefs(partition: String?)
        case fat(handle: OpaquePointer)
        case fatBDL(stack: WearLevelledBlockDevice)
    }

    /// Filesystem implementation.
    public let kind: FileSystemKind
    /// VFS mount prefix, for example `/spiffs`.
    public let mountPath: String
    var backend: Backend?

    init(kind: FileSystemKind, mountPath: String, backend: Backend) {
        self.kind = kind
        self.mountPath = mountPath
        self.backend = backend
    }

    /// Mounts a filesystem into the VFS.
    ///
    /// - Parameters:
    ///   - kind: Filesystem implementation to mount.
    ///   - path: VFS mount prefix, for example `/spiffs` or `/spiflash`.
    ///   - partition: Data partition label; `nil` selects the first partition
    ///     with the matching subtype.
    /// - formatIfMountFailed: Format the partition when mounting fails
    ///     because it contains no valid filesystem. Ignored when `.fat` is
    ///     mounted with `readOnly: true` (the raw read-only FATFS mount cannot
    ///     format).
    ///   - readOnly: Mount read-only. Supported by `.littlefs` and `.fat`
    ///     (for `.fat` this uses the raw read-only mount path, without wear
    ///     levelling). Passing `true` for `.spiffs` throws
    ///     `EspError.invalidArg`.
    ///   - maxOpenFiles: Maximum simultaneously open files (must be at least 1).
    /// - Throws: `EspError` if the mount fails or arguments are invalid.
    ///   `EspError.notSupported` means the backend component was not linked.
    ///   The FATFS `.fat` backend requires the `fatfs` and `wear_levelling`
    ///   components to be force-linked by the application; SPIFFS and LittleFS
    ///   similarly require `spiffs` and `joltwallet__littlefs` respectively.
    public static func mount(
        _ kind: FileSystemKind,
        at path: String,
        partition: String? = nil,
        formatIfMountFailed: Bool = false,
        readOnly: Bool = false,
        maxOpenFiles: Int = 5
    ) throws(EspError) -> FileSystem {
        try validateMountPath(path)
        guard maxOpenFiles >= 1, let maxFiles = UInt32(exactly: maxOpenFiles) else {
            throw EspError.invalidArg
        }
        let label: String?
        if let partition, !partition.isEmpty {
            try validateCString(partition)
            label = partition
        } else {
            label = nil
        }

        switch kind {
            case .spiffs:
                if readOnly {
                    throw EspError.invalidArg
                }
                let code = withCPath(path) { basePath in
                    withOptionalCPath(label) { partitionLabel in
                        shim_storage_spiffs_mount(
                            basePath, partitionLabel, maxFiles, formatIfMountFailed
                        )
                    }
                }
                guard code == EspError.ok.code else { throw EspError(code: code) }
                return FileSystem(
                    kind: .spiffs, mountPath: path, backend: .spiffs(partition: label)
                )
            case .littlefs:
                let code = withCPath(path) { basePath in
                    withOptionalCPath(label) { partitionLabel in
                        shim_storage_littlefs_mount(
                            basePath, partitionLabel, formatIfMountFailed, readOnly
                        )
                    }
                }
                guard code == EspError.ok.code else { throw EspError(code: code) }
                return FileSystem(
                    kind: .littlefs, mountPath: path, backend: .littlefs(partition: label)
                )
            case .fat:
                var handle: OpaquePointer? = nil
                let code = withCPath(path) { basePath in
                    withOptionalCPath(label) { partitionLabel in
                        shim_storage_fat_mount(
                            basePath, partitionLabel, readOnly, formatIfMountFailed,
                            maxFiles, &handle
                        )
                    }
                }
                guard code == EspError.ok.code, let handle else {
                    throw EspError(code: code == EspError.ok.code ? EspError.fail.code : code)
                }
                return FileSystem(kind: .fat, mountPath: path, backend: .fat(handle: handle))
        }
    }

    /// Returns space usage for the mounted filesystem.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the query fails.
    public func info() throws(EspError) -> FileSystemInfo {
        guard let backend else { throw EspError.invalidState }
        switch backend {
            case .spiffs(let partition):
                var total: UInt64 = 0
                var used: UInt64 = 0
                let code = withOptionalCPath(partition) { label in
                    shim_storage_spiffs_info(label, &total, &used)
                }
                guard code == EspError.ok.code else { throw EspError(code: code) }
                return makeInfo(total: total, used: used, free: total >= used ? total - used : 0)
            case .littlefs(let partition):
                var total: UInt64 = 0
                var used: UInt64 = 0
                let code = withOptionalCPath(partition) { label in
                    shim_storage_littlefs_info(label, &total, &used)
                }
                guard code == EspError.ok.code else { throw EspError(code: code) }
                return makeInfo(total: total, used: used, free: total >= used ? total - used : 0)
            case .fat(let handle):
                var total: UInt64 = 0
                var free: UInt64 = 0
                let code = shim_storage_fat_info(handle, &total, &free)
                guard code == EspError.ok.code else { throw EspError(code: code) }
                return makeInfo(total: total, used: total >= free ? total - free : 0, free: free)
            case .fatBDL(let stack):
                return try stack.fatInfo(at: mountPath)
        }
    }

    /// Runs the SPIFFS integrity check on the mounted partition.
    ///
    /// - Throws: `EspError.invalidArg` when the mount is not `.spiffs`,
    ///   `EspError.invalidState` when unmounted, or the check error.
    public func check() throws(EspError) {
        guard let backend else { throw EspError.invalidState }
        guard case .spiffs(let partition) = backend else {
            throw EspError.invalidArg
        }
        let code = withOptionalCPath(partition) { label in
            shim_storage_spiffs_check(label)
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Unmounts the filesystem and releases its mount registration.
    ///
    /// Idempotent: calling it again after a successful unmount succeeds
    /// without touching the VFS. Ownership of the backend is cleared only
    /// after the VFS unmount succeeds (or reports `ESP_ERR_INVALID_STATE`,
    /// meaning it was already unmounted). On any other error the backend is
    /// kept so a later retry or `deinit` can try again.
    ///
    /// For a filesystem mounted through `WearLevelledBlockDevice.mountFat(at:)`,
    /// this throws `EspError.invalidState` if the underlying block device stack
    /// was already released; `release()` refuses to do that while a mount is
    /// live.
    ///
    /// - Throws: `EspError` if unmounting fails.
    public func unmount() throws(EspError) {
        guard let backend else { return }
        var code: Int32
        switch backend {
            case .spiffs(let partition):
                code = withOptionalCPath(partition) { label in
                    shim_storage_spiffs_unmount(label)
                }
            case .littlefs(let partition):
                code = withOptionalCPath(partition) { label in
                    shim_storage_littlefs_unmount(label)
                }
            case .fat(let handle):
                code = shim_storage_fat_unmount(handle)
            case .fatBDL(let stack):
                guard !stack.isReleased else {
                    throw EspError.invalidState
                }
                code = stack.fatUnmount(at: mountPath)
        }
        if code == EspError.ok.code || code == EspError.invalidState.code {
            if case .fatBDL(let stack) = backend {
                stack.noteUnmounted()
            }
            self.backend = nil
            return
        }
        throw EspError(code: code)
    }

    deinit {
        if backend != nil {
            try? unmount()
        }
    }

    // MARK: - Path helpers

    static func validateMountPath(_ path: String) throws(EspError) {
        let bytes = Array(path.utf8)
        guard bytes.first == 0x2F else { throw EspError.invalidArg }
        for byte in bytes where byte == 0 {
            throw EspError.invalidArg
        }
    }

    static func validateCString(_ value: String) throws(EspError) {
        for byte in value.utf8 where byte == 0 {
            throw EspError.invalidArg
        }
    }

    /// Resolves a path relative to the mount point into an absolute VFS path.
    func resolvedPath(_ relativePath: String) throws(EspError) -> String {
        if relativePath.isEmpty {
            return mountPath
        }
        let bytes = Array(relativePath.utf8)
        if bytes.first == 0x2F {
            throw EspError.invalidArg
        }
        for byte in bytes where byte == 0 {
            throw EspError.invalidArg
        }
        return mountPath + "/" + relativePath
    }

    private func makeInfo(total: UInt64, used: UInt64, free: UInt64) -> FileSystemInfo {
        FileSystemInfo(totalBytes: Int(total), usedBytes: Int(used), freeBytes: Int(free))
    }
}

// MARK: - C string bridging (internal)

func withCPath<T>(_ value: String, _ body: (UnsafePointer<CChar>?) -> T) -> T {
    let bytes = Array(value.utf8CString)
    return bytes.withUnsafeBufferPointer { buffer in
        body(buffer.baseAddress)
    }
}

func withOptionalCPath<T>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
    guard let value else { return body(nil) }
    return withCPath(value, body)
}

func withTwoCPaths<T>(
    _ first: String,
    _ second: String,
    _ body: (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> T
) -> T {
    let firstBytes = Array(first.utf8CString)
    let secondBytes = Array(second.utf8CString)
    return firstBytes.withUnsafeBufferPointer { firstBuffer in
        secondBytes.withUnsafeBufferPointer { secondBuffer in
            body(firstBuffer.baseAddress, secondBuffer.baseAddress)
        }
    }
}

func storageFixedString<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        return String(decoding: bytes[0..<end], as: UTF8.self)
    }
}

func storageCString(_ buffer: [CChar]) -> String {
    let end = buffer.firstIndex(of: 0) ?? buffer.count
    var bytes: [UInt8] = []
    bytes.reserveCapacity(end)
    for index in 0..<end {
        bytes.append(UInt8(bitPattern: buffer[index]))
    }
    return String(decoding: bytes, as: UTF8.self)
}
