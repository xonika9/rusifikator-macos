import Darwin
import Foundation

enum OwnerOnlyFileIO {
    enum ReadResult: Equatable, Sendable {
        case loaded(Data)
        case missing
        case failed
    }

    static func posixError(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: nil)
    }

    static func tightenExistingDirectoryPermissionsIfOwned(at directoryURL: URL) {
        directoryURL.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                return
            }

            var directoryDescriptor: Int32 = -1
            while true {
                directoryDescriptor = Darwin.open(
                    path,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
                if directoryDescriptor >= 0 {
                    break
                }
                if errno == EINTR {
                    continue
                }
                return
            }
            defer {
                _ = Darwin.close(directoryDescriptor)
            }

            var directoryStat = stat()
            guard Darwin.fstat(directoryDescriptor, &directoryStat) == 0,
                  (directoryStat.st_mode & S_IFMT) == S_IFDIR,
                  directoryStat.st_uid == geteuid(),
                  (directoryStat.st_mode & S_ISVTX) == 0
            else {
                return
            }

            let currentPermissions = directoryStat.st_mode & 0o777
            guard (currentPermissions & 0o077) != 0 else {
                return
            }

            while Darwin.fchmod(directoryDescriptor, currentPermissions & 0o700) != 0 {
                if errno == EINTR {
                    continue
                }
                break
            }
        }
    }

    static func readRegularFile(
        at url: URL,
        maximumBytes: Int,
        afterStat: ((URL) -> Void)? = nil
    ) -> ReadResult {
        let limit = max(0, maximumBytes)
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                return .failed
            }

            var fileDescriptor: Int32 = -1
            while true {
                fileDescriptor = Darwin.open(
                    path,
                    O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
                )
                if fileDescriptor >= 0 {
                    break
                }
                let openErrno = errno
                if openErrno == EINTR {
                    continue
                }
                return openErrno == ENOENT ? .missing : .failed
            }
            defer {
                _ = Darwin.close(fileDescriptor)
            }

            var fileStat = stat()
            guard Darwin.fstat(fileDescriptor, &fileStat) == 0 else {
                return .failed
            }
            guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
                return .failed
            }
            guard fileStat.st_size >= 0,
                  fileStat.st_size <= Int64(limit) else {
                return .failed
            }

            afterStat?(url)

            let expectedSize = Int(fileStat.st_size)
            var data = Data()
            if expectedSize > 0 {
                data.reserveCapacity(expectedSize)
            }

            let chunkSize = 64 * 1024
            var buffer = [UInt8](repeating: 0, count: chunkSize)

            while true {
                let remaining = limit - data.count
                // Request up to remaining + 1 bytes so growth past the cap after fstat
                // is detected even after reading exactly maximumBytes.
                let bytesToRead = remaining >= chunkSize ? chunkSize : remaining + 1
                let (bytesRead, readErrno): (Int, Int32) = buffer.withUnsafeMutableBytes { rawBuffer in
                    guard let baseAddress = rawBuffer.baseAddress else {
                        return (-1, EINVAL)
                    }
                    let count = Darwin.read(fileDescriptor, baseAddress, bytesToRead)
                    return (count, count < 0 ? errno : 0)
                }
                if bytesRead < 0 {
                    if readErrno == EINTR {
                        continue
                    }
                    return .failed
                }
                if bytesRead == 0 {
                    break
                }
                if bytesRead > remaining {
                    return .failed
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            }

            return .loaded(data)
        }
    }

    static func writeAtomically(
        _ data: Data,
        to destinationURL: URL,
        beforeWrite: ((URL) throws -> Void)? = nil,
        beforeReplace: ((URL) throws -> Void)? = nil
    ) throws {
        let directoryURL = destinationURL.deletingLastPathComponent()
        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let fileDescriptor: Int32 = try temporaryURL.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                throw posixError(EINVAL)
            }
            while true {
                let descriptor = Darwin.open(
                    path,
                    O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                    0o600
                )
                if descriptor >= 0 {
                    return descriptor
                }
                let openErrno = errno
                if openErrno == EINTR {
                    continue
                }
                throw posixError(openErrno)
            }
        }

        var openDescriptor: Int32? = fileDescriptor
        var didReplace = false
        defer {
            if let openDescriptor {
                _ = Darwin.close(openDescriptor)
            }
            if !didReplace {
                _ = temporaryURL.withUnsafeFileSystemRepresentation { path in
                    path.map { Darwin.unlink($0) } ?? -1
                }
            }
        }

        while Darwin.fchmod(fileDescriptor, 0o600) != 0 {
            let chmodErrno = errno
            if chmodErrno == EINTR {
                continue
            }
            throw posixError(chmodErrno)
        }
        try beforeWrite?(temporaryURL)
        try writeAll(data, to: fileDescriptor)
        guard Darwin.close(fileDescriptor) == 0 else {
            let closeErrno = errno
            openDescriptor = nil
            throw posixError(closeErrno)
        }
        openDescriptor = nil
        try beforeReplace?(temporaryURL)
        try temporaryURL.withUnsafeFileSystemRepresentation { sourcePath in
            guard let sourcePath else {
                throw posixError(EINVAL)
            }
            try destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let destinationPath else {
                    throw posixError(EINVAL)
                }
                guard Darwin.rename(sourcePath, destinationPath) == 0 else {
                    throw posixError(errno)
                }
            }
        }
        didReplace = true
    }

    static func writeAll(
        _ data: Data,
        to fileDescriptor: Int32,
        writeOperation: (Int32, UnsafeRawPointer, Int) -> Int = { descriptor, buffer, count in
            Darwin.write(descriptor, buffer, count)
        }
    ) throws {
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return
            }
            var offset = 0
            while offset < buffer.count {
                let written = writeOperation(
                    fileDescriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )
                if written < 0 {
                    let writeErrno = errno
                    if writeErrno == EINTR {
                        continue
                    }
                    throw posixError(writeErrno)
                }
                if written == 0 {
                    throw posixError(EIO)
                }
                offset += written
            }
        }
    }
}
