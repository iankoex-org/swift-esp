//
//  FileSystemOperations.swift
//  ESPStorage
//
//  File and directory operations on a mounted filesystem.
//

import CESPStorage
import ESPCore

extension FileSystem {
    /// Returns whether a file or directory exists at `path`.
    ///
    /// Paths are relative to the mount point. Returns `false` when the
    /// filesystem is unmounted or the path is invalid.
    public func exists(_ path: String) -> Bool {
        guard backend != nil, let fullPath = try? resolvedPath(path) else {
            return false
        }
        return withCPath(fullPath) { shim_storage_file_exists($0) }
    }

    /// Returns metadata for a file or directory.
    ///
    /// Errors are coarse: missing entries map to `EspError.notFound`,
    /// allocation failure to `EspError.noMem`, invalid arguments to
    /// `EspError.invalidArg`, and other OS failures to `EspError.fail`.
    ///
    /// - Throws: `EspError.notFound` when the entry does not exist,
    ///   `EspError.invalidState` when unmounted, or `EspError.invalidArg`
    ///   for an invalid path.
    public func metadata(of path: String) throws(EspError) -> FileMetadata {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        var info = shim_storage_stat_t()
        let code = withCPath(fullPath) { shim_storage_file_stat($0, &info) }
        guard code == EspError.ok.code else { throw EspError(code: code) }

        var dateBuffer = [CChar](repeating: 0, count: 16)
        shim_storage_format_date(info.mtime, &dateBuffer, UInt64(dateBuffer.count))
        var timeBuffer = [CChar](repeating: 0, count: 32)
        shim_storage_format_time(info.mtime, &timeBuffer, UInt64(timeBuffer.count))
        let timestamp = FileTimestamp(
            unixSeconds: info.mtime,
            date: storageCString(dateBuffer),
            text: storageCString(timeBuffer)
        )
        return FileMetadata(
            size: Int(info.size),
            isDirectory: info.is_directory,
            modified: timestamp
        )
    }

    /// Writes UTF-8 text to a file, creating or truncating it unless
    /// `append` is `true`.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the write fails.
    public func write(_ text: String, to path: String, append: Bool = false) throws(EspError) {
        try write(Array(text.utf8), to: path, append: append)
    }

    /// Writes bytes to a file, creating or truncating it unless `append` is
    /// `true`.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the write fails.
    public func write(_ bytes: [UInt8], to path: String, append: Bool = false) throws(EspError) {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        let code = withCPath(fullPath) { pathPointer in
            bytes.withUnsafeBufferPointer { buffer in
                shim_storage_file_write(
                    pathPointer, buffer.baseAddress, UInt64(buffer.count), append
                )
            }
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Reads the full contents of a file.
    ///
    /// Allocates a buffer for the entire file on the heap; for large files on
    /// memory-constrained targets prefer `readLine(_:)` (streaming first line)
    /// or `md5(of:)` (chunked hashing). Errors are coarse: missing entries map
    /// to `EspError.notFound`, allocation failure to `EspError.noMem`, invalid
    /// arguments to `EspError.invalidArg`, and other OS failures to
    /// `EspError.fail`.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the read fails.
    public func readBytes(_ path: String) throws(EspError) -> [UInt8] {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        var pointer: UnsafeMutablePointer<UInt8>? = nil
        var length: UInt64 = 0
        let code = withCPath(fullPath) { shim_storage_file_read($0, &pointer, &length) }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        guard let pointer else { return [] }
        defer { shim_storage_buffer_free(pointer) }
        return Array(UnsafeBufferPointer(start: pointer, count: Int(length)))
    }

    /// Reads a file and decodes its contents as UTF-8.
    ///
    /// Allocates the entire file on the heap (same full-file semantics as
    /// `readBytes(_:)`); use `readLine(_:)` to stream just the first line.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the read fails.
    public func readString(_ path: String) throws(EspError) -> String {
        let bytes = try readBytes(path)
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Reads the first line of a file, without its trailing CR/LF.
    ///
    /// Streams the file in small chunks and allocates only the returned line,
    /// not the whole file (mirrors upstream `fgets` memory behavior). The line
    /// ends at the first `\n` or `\r` byte or at end of file.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the read fails.
    public func readLine(_ path: String) throws(EspError) -> String {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        var pointer: UnsafeMutablePointer<UInt8>? = nil
        var length: UInt64 = 0
        let code = withCPath(fullPath) {
            shim_storage_file_read_line($0, &pointer, &length)
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        guard let pointer else { return "" }
        defer { shim_storage_buffer_free(pointer) }
        return String(
            decoding: UnsafeBufferPointer(start: pointer, count: Int(length)),
            as: UTF8.self
        )
    }

    /// Renames or moves a file or directory within the mounted filesystem.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the rename fails.
    public func rename(_ path: String, to newPath: String) throws(EspError) {
        guard backend != nil else { throw EspError.invalidState }
        let fromPath = try resolvedPath(path)
        let targetPath = try resolvedPath(newPath)
        let code = withTwoCPaths(fromPath, targetPath) { shim_storage_file_rename($0, $1) }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Removes a file or an empty directory.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the removal fails.
    public func remove(_ path: String) throws(EspError) {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        let code = withCPath(fullPath) { shim_storage_file_remove($0) }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Creates a directory.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or creation fails.
    public func createDirectory(_ path: String) throws(EspError) {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        let code = withCPath(fullPath) { shim_storage_directory_create($0) }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }

    /// Lists directory entries, in filesystem order.
    ///
    /// - Parameter path: Directory relative to the mount point; empty lists
    ///   the mount root.
    /// - Throws: `EspError` if the filesystem is unmounted or opening the
    ///   directory fails.
    public func entries(in path: String = "") throws(EspError) -> [DirectoryEntry] {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = path.isEmpty ? mountPath : try resolvedPath(path)
        var entriesPointer: UnsafeMutablePointer<shim_storage_dir_entry_t>? = nil
        var count: UInt64 = 0
        let code = withCPath(fullPath) {
            shim_storage_directory_list($0, &entriesPointer, &count)
        }
        guard code == EspError.ok.code else { throw EspError(code: code) }
        guard let entriesPointer else { return [] }
        defer { shim_storage_directory_free(entriesPointer) }
        var result: [DirectoryEntry] = []
        result.reserveCapacity(Int(count))
        for index in 0..<Int(count) {
            let entry = entriesPointer[index]
            result.append(
                DirectoryEntry(
                    name: storageFixedString(entry.name),
                    isDirectory: entry.is_directory != 0
                )
            )
        }
        return result
    }

    /// Flushes cached file data and metadata to the filesystem.
    ///
    /// - Throws: `EspError` if the filesystem is unmounted or the sync fails.
    public func synchronize(_ path: String) throws(EspError) {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        let code = withCPath(fullPath) { shim_storage_file_sync($0) }
        guard code == EspError.ok.code else { throw EspError(code: code) }
    }
}
