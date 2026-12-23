//
//  FileSystemMD5.swift
//  ESPStorage
//
//  Chunked MD5 digest of a file (PSA Crypto via the internal C target).
//

import CESPStorage
import ESPCore

extension FileSystem {
    /// Computes the MD5 digest of a file, reading it in 64-byte chunks.
    ///
    /// - Parameter path: File path relative to the mount point.
    /// - Returns: 32 lowercase hexadecimal characters.
    /// - Throws: `EspError` if the filesystem is unmounted or the file cannot
    ///   be opened or hashed.
    public func md5(of path: String) throws(EspError) -> String {
        guard backend != nil else { throw EspError.invalidState }
        let fullPath = try resolvedPath(path)
        var digest = [UInt8](repeating: 0, count: 16)
        let code = withCPath(fullPath) { shim_storage_file_md5($0, &digest) }
        guard code == EspError.ok.code else { throw EspError(code: code) }

        let digits = Array("0123456789abcdef".utf8)
        var output = [UInt8](repeating: 0, count: 32)
        for index in 0..<16 {
            let byte = digest[index]
            output[index * 2] = digits[Int(byte >> 4)]
            output[index * 2 + 1] = digits[Int(byte & 0x0F)]
        }
        return String(decoding: output, as: UTF8.self)
    }
}
