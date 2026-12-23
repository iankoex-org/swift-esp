//
//  WearLevelledBlockDevice.swift
//  ESPStorage
//
//  Block Device Layer stack (partition BDL -> wear-levelling BDL) for FATFS.
//

import CESPStorage
import ESPCore

/// A wear-levelled block device built on a flash partition through the
/// Block Device Layer.
///
/// The stack matches ESP-IDF's BDL FatFS path:
///
/// ```
/// FatFS (VFS/POSIX) -> diskio_bdl -> WL BDL -> partition BDL -> SPI flash
/// ```
///
/// The application must link and force-link the `fatfs`, `esp_blockdev`,
/// `esp_partition` and `wear_levelling` components; otherwise creation or
/// mounting throws `EspError.notSupported`.
///
/// Call `release()` after unmounting every `FileSystem` mounted on this device
/// (the example flow is `fs.unmount()` then `try stack.release()`). Live
/// mounts are tracked: `release()` throws `EspError.invalidState` while any
/// mount is still active, so the block device cannot be freed underneath a
/// registered VFS mount. `release()` is idempotent after it succeeds, and
/// `deinit` releases the BDL stack if it is still owned.
public final class WearLevelledBlockDevice {
    var handle: OpaquePointer?
    private var liveMounts: Int = 0
    /// Whether the BDL stack has been released.
    var isReleased: Bool { handle == nil }
    /// Geometry of the underlying partition block device.
    public let partitionGeometry: BlockDeviceGeometry
    /// Geometry of the wear-levelled block device mounted on top of it.
    public let geometry: BlockDeviceGeometry

    /// Creates a partition BDL and a wear-levelling BDL on top of it.
    ///
    /// - Parameter partition: Label of a `data/fat` partition. Must be
    ///   non-empty and contain no NUL byte.
    /// - Throws: `EspError.invalidArg` for an empty or NUL-containing label,
    ///   `EspError.notSupported` if the BDL/wear-levelling components are not
    ///   linked, or another `EspError` if the partition or BDL stack cannot be
    ///   created.
    public init(partition: String = "storage") throws(EspError) {
        guard !partition.isEmpty else { throw EspError.invalidArg }
        try FileSystem.validateCString(partition)
        var stack: OpaquePointer? = nil
        let code = withCPath(partition) { shim_storage_bdl_stack_create($0, &stack) }
        guard code == EspError.ok.code, let stack else {
            throw EspError(code: code == EspError.ok.code ? EspError.fail.code : code)
        }
        var partitionGeometry = shim_storage_bdl_geometry_t()
        var wearLevelledGeometry = shim_storage_bdl_geometry_t()
        shim_storage_bdl_stack_geometry(stack, &partitionGeometry, &wearLevelledGeometry)
        self.handle = stack
        self.partitionGeometry = BlockDeviceGeometry(
            diskSize: partitionGeometry.disk_size,
            eraseSize: partitionGeometry.erase_size,
            readSize: partitionGeometry.read_size,
            writeSize: partitionGeometry.write_size
        )
        self.geometry = BlockDeviceGeometry(
            diskSize: wearLevelledGeometry.disk_size,
            eraseSize: wearLevelledGeometry.erase_size,
            readSize: wearLevelledGeometry.read_size,
            writeSize: wearLevelledGeometry.write_size
        )
    }

    /// Mounts FATFS over this wear-levelled BDL device.
    ///
    /// - Parameters:
    ///   - path: VFS mount prefix, for example `/spiflash`.
    ///   - formatIfMountFailed: Format the device when mounting fails.
    ///   - maxOpenFiles: Maximum simultaneously open files.
    /// - Returns: The mounted filesystem; unmount it before calling `release()`.
    /// - Throws: `EspError.invalidState` if the stack was released,
    ///   `EspError.invalidArg` for invalid arguments, or `EspError` if
    ///   mounting fails.
    public func mountFat(
        at path: String,
        formatIfMountFailed: Bool = true,
        maxOpenFiles: Int = 4
    ) throws(EspError) -> FileSystem {
        guard let handle else { throw EspError.invalidState }
        try FileSystem.validateMountPath(path)
        guard maxOpenFiles >= 1, let maxFiles = UInt32(exactly: maxOpenFiles) else {
            throw EspError.invalidArg
        }
        let code = withCPath(path) {
            shim_storage_bdl_fat_mount(handle, $0, formatIfMountFailed, maxFiles)
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        liveMounts += 1
        return FileSystem(kind: .fat, mountPath: path, backend: .fatBDL(stack: self))
    }

    func fatInfo(at path: String) throws(EspError) -> FileSystemInfo {
        guard let handle else { throw EspError.invalidState }
        var total: UInt64 = 0
        var free: UInt64 = 0
        let code = withCPath(path) { shim_storage_bdl_fat_info(handle, $0, &total, &free) }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        return FileSystemInfo(
            totalBytes: Int(total),
            usedBytes: Int(total >= free ? total - free : 0),
            freeBytes: Int(free)
        )
    }

    func fatUnmount(at path: String) -> Int32 {
        guard let handle else { return EspError.invalidState.code }
        return withCPath(path) { shim_storage_bdl_fat_unmount(handle, $0) }
    }

    /// Records that a mounted `FileSystem` unmounted successfully (or was
    /// already unmounted by the VFS).
    func noteUnmounted() {
        if liveMounts > 0 {
            liveMounts -= 1
        }
    }

    /// Releases the wear-levelled BDL and its partition BDL. Idempotent.
    ///
    /// - Throws: `EspError.invalidState` if any `FileSystem` mounted through
    ///   this stack is still live. Unmount those filesystems first, then call
    ///   `release()` again. A subsequent call after a successful release is a
    ///   no-op.
    public func release() throws(EspError) {
        guard let handle else { return }
        guard liveMounts == 0 else { throw EspError.invalidState }
        self.handle = nil
        shim_storage_bdl_stack_release(handle)
    }

    deinit {
        if liveMounts == 0, let handle {
            shim_storage_bdl_stack_release(handle)
        }
    }
}
