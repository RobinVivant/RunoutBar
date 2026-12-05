import Darwin
import Foundation

/// Shared atomic `0600` POSIX file read/write helper so rebuilding an ad-hoc signed app
/// never triggers macOS login Keychain prompts.
enum SecureFileStore {
    static func writeAtomic(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        }
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var closed = false
        var renamed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tmp.path) }
        }
        guard Darwin.fchmod(fd, 0o600) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if written == 0 {
                    throw POSIXError(.EIO)
                }
                offset += written
            }
        }
        guard Darwin.fsync(fd) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let closeResult = Darwin.close(fd)
        closed = true
        guard closeResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard Darwin.rename(tmp.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        renamed = true
    }

    static func remove(at url: URL) throws {
        if Darwin.unlink(url.path) != 0 {
            let err = errno
            if err != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
        }
    }
}
