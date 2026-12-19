import Darwin
import Foundation

struct ConversionError: LocalizedError {
    let message: String
    let io: (url: URL, code: Int32)?
    init(_ message: String, io: (URL, Int32)? = nil) {
        self.message = message
        self.io = io
    }
    var errorDescription: String? { message }
}

// Each handle belongs to one worker. Positional I/O keeps random reads from
// changing the write offset and supports images larger than 4 GiB.
final class DiskFile {
    let url: URL
    private(set) var descriptor: Int32

    init(_ url: URL, create: Bool = false) throws {
        self.url = url
        descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, (create ? O_RDWR | O_CREAT | O_EXCL : O_RDONLY | O_NONBLOCK) | O_CLOEXEC, 0o600)
        }
        guard descriptor >= 0 else { throw Self.failure(url, errno) }
    }

    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    static func failure(_ url: URL, _ code: Int32) -> ConversionError {
        let detail = code == EEXIST ? tr("Die Zieldatei existiert bereits.") :
            NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
        return ConversionError("„\(url.lastPathComponent)“ – \(detail)", io: (url, code))
    }

    func length() throws -> Int {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.failure(url, errno) }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ConversionError(tr("Bitte eine reguläre Datei auswählen."))
        }
        return Int(info.st_size)
    }

    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) throws {
        var done = 0
        while done < buffer.count {
            let count = pread(descriptor, buffer.baseAddress!.advanced(by: done),
                              buffer.count - done, off_t(offset + done))
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Self.failure(url, errno) }
            guard count > 0 else { throw ConversionError(tr("Unerwartetes Dateiende in „%@“.", url.lastPathComponent)) }
            done += count
        }
    }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) throws {
        var done = 0
        while done < bytes.count {
            let count = pwrite(descriptor, bytes.baseAddress!.advanced(by: done),
                               bytes.count - done, off_t(offset + done))
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Self.failure(url, count == 0 ? EIO : errno) }
            done += count
        }
    }

    func finish() throws {
        guard fsync(descriptor) == 0 else { throw Self.failure(url, errno) }
        let status = Darwin.close(descriptor)
        descriptor = -1
        guard status == 0 else { throw Self.failure(url, errno) }
    }

    // Same-directory exclusive rename also protects files created during conversion.
    func publish(to destination: URL) throws {
        try Self.publish(url, to: destination)
    }

    static func publish(_ url: URL, to destination: URL) throws {
        // The NAS can acknowledge a rename late. Never replay an ambiguous
        // publication, particularly when extraction auto-numbers directories.
        do { try publishOnce(url, to: destination) }
        catch let failure as ConversionError { throw ConversionError(failure.message) }
    }

    private static func publishOnce(_ url: URL, to destination: URL) throws {
        let error = url.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { target -> Int32 in
                guard let source, let target else { return EINVAL }
                return renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
        guard error != 0 else { return }
        guard error == ENOTSUP || error == EOPNOTSUPP else { throw failure(destination, error) }
        try publishWithReservation(url, to: destination)
    }

    // Some SMB servers allow plain rename but neither RENAME_EXCL nor hard
    // links. Reserve the exact name exclusively, then replace our empty entry.
    // The verified data stays on the same volume, even for large WUD images.
    static func publishWithReservation(_ url: URL, to destination: URL) throws {
        try Task.checkCancellation()
        var source = stat()
        guard lstat(url.path, &source) == 0 else { throw failure(url, errno) }
        let kind = source.st_mode & S_IFMT
        let folder = kind == S_IFDIR
        guard folder || kind == S_IFREG else { throw failure(url, EINVAL) }

        let fd: Int32
        if folder {
            guard mkdir(destination.path, 0o700) == 0 else { throw failure(destination, errno) }
            fd = open(destination.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        } else {
            fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { throw failure(destination, errno) }
        defer { close(fd) }
        var reserved = stat()
        guard fstat(fd, &reserved) == 0 else { throw failure(destination, errno) }

        func stillReserved() -> Bool {
            var current = stat()
            return lstat(destination.path, &current) == 0 &&
                current.st_mode & S_IFMT == kind &&
                current.st_dev == reserved.st_dev && current.st_ino == reserved.st_ino &&
                (folder || current.st_size == 0)
        }

        // Never recursively remove a destination. A network error can also
        // arrive after a successful rename, so check the reservation again.
        var renamed = false
        defer {
            if !renamed && stillReserved() {
                if folder { _ = rmdir(destination.path) } else { _ = unlink(destination.path) }
            }
        }
        try Task.checkCancellation()
        guard stillReserved() else { throw failure(destination, EEXIST) }
        guard Darwin.rename(url.path, destination.path) == 0 else { throw failure(destination, errno) }
        renamed = true
        var result = stat()
        guard lstat(destination.path, &result) == 0 else { throw failure(destination, errno) }
        guard result.st_mode & S_IFMT == kind, folder || result.st_size == source.st_size else {
            throw failure(destination, EIO)
        }
    }
}

extension DiskFile {
    static func isRemote(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
    }
}

// Bounded by callers. Only the result crosses threads, and all access to it
// is synchronized. No shared archive reader/writer enters these operations.
final class FileJob<Value: Sendable>: @unchecked Sendable {
    private let condition = NSCondition()
    private var result: Result<Value, Error>?

    init(_ operation: @escaping @Sendable () throws -> Value) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let value = Result { try operation() }
            condition.lock()
            result = value
            condition.broadcast()
            condition.unlock()
        }
    }

    func wait() throws -> Value {
        condition.lock()
        defer { condition.unlock() }
        while result == nil { condition.wait() }
        return try result!.get()
    }
}
