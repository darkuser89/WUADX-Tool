import Darwin
import Foundation

struct ConversionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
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
        return ConversionError("„\(url.lastPathComponent)“ – \(detail)")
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
        let status = url.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { target in
                renamex_np(source!, target!, UInt32(RENAME_EXCL))
            }
        }
        guard status == 0 else { throw Self.failure(destination, errno) }
    }
}
