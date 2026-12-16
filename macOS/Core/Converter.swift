import CryptoKit
import Foundation

struct Update: Sendable {
    enum Phase: String, Sendable {
        case compress = "Komprimieren"
        case decompress = "Dekomprimieren"
        case verify = "Überprüfen"
    }

    let phase: Phase
    let completed: Int
    let total: Int
    var fraction: Double { Double(completed) / Double(total) }
}

struct Converter {
    let source: URL
    let destination: URL
    var verify = true

    func run(expected: ImageInfo? = nil, progress: (Update) -> Void = { _ in }) throws -> Int {
        let input = try DiscImage(source)
        if let expected, input.info != expected {
            throw ConversionError(tr("Die Eingabedatei hat sich geändert. Bitte erneut auswählen."))
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw DiskFile.failure(destination, EEXIST)
        }
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".wudcompress-\(UUID().uuidString).part")
        let output = try DiskFile(temp, create: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: temp) } }

        if input.info.compressed {
            try stream(input, into: output, comparing: nil, progress: progress)
        } else {
            try compress(input, into: output, progress: progress)
        }
        let bytes = try output.length()
        try output.finish()
        try Task.checkCancellation()
        if verify {
            let result = try DiscImage(temp, raw: input.info.compressed)
            guard result.info.compressed != input.info.compressed,
                  result.info.originalBytes == input.info.originalBytes else {
                throw ConversionError(tr("Dateiformat oder Größe stimmen nach der Konvertierung nicht überein."))
            }
            try stream(input, into: nil, comparing: result, progress: progress)
        }
        guard try input.file.length() == input.info.diskBytes else {
            throw ConversionError(tr("Die Größe der Eingabedatei hat sich geändert."))
        }
        try Task.checkCancellation()
        try output.publish(to: destination)
        published = true
        return bytes
    }

    private func compress(_ input: DiscImage, into output: DiskFile, progress: (Update) -> Void) throws {
        let length = input.info.originalBytes
        let block = WUX.sectorSize
        let count = (length + block - 1) / block
        let start = WUX.dataOffset(entries: count, sector: block)
        try WUX.header(length: length).withUnsafeBytes { try output.write($0, at: 0) }

        var lookup = [SHA256.Digest: UInt32](minimumCapacity: count)
        var table = [UInt32]()
        table.reserveCapacity(count)
        // A WUX sector stays 32 KiB. Transfer up to 64 sectors at once and
        // compare duplicates in the pending output before reading from disk.
        let batch = 64 * block
        var inputBytes = [UInt8](repeating: 0, count: batch)
        var pending = [UInt8](repeating: 0, count: batch)
        var previous = [UInt8](repeating: 0, count: block)
        var cached: UInt32?
        var written = 0
        var used = 0
        var nextReport = 0
        func flush() throws {
            guard used > 0 else { return }
            try pending.withUnsafeBytes {
                try output.write(UnsafeRawBufferPointer(rebasing: $0[..<used]), at: start + written)
            }
            written += used
            used = 0
        }
        for offset in stride(from: 0, to: length, by: batch) {
            try Task.checkCancellation()
            if offset >= nextReport {
                progress(Update(phase: .compress, completed: offset, total: length))
                nextReport = offset + max(batch, length / 1000)
            }
            let size = min(batch, length - offset)
            try inputBytes.withUnsafeMutableBytes { bytes in
                try input.file.read(into: UnsafeMutableRawBufferPointer(rebasing: bytes[..<size]), at: offset)
                let end = ((size + block - 1) / block) * block
                if size < end { bytes[size..<end].initializeMemory(as: UInt8.self, repeating: 0) }
                for pos in stride(from: 0, to: size, by: block) {
                    let sector = UnsafeRawBufferPointer(rebasing: bytes[pos..<(pos + block)])
                    let digest = SHA256.hash(data: sector)
                    if let index = lookup[digest] {
                        let location = Int(index) * block
                        let equal: Bool
                        if location >= written {
                            equal = pending.withUnsafeBytes {
                                memcmp($0.baseAddress! + (location - written), sector.baseAddress!, block) == 0
                            }
                        } else {
                            if cached != index {
                                try previous.withUnsafeMutableBytes {
                                    try output.read(into: $0, at: start + location)
                                }
                                cached = index
                            }
                            equal = previous.withUnsafeBytes { memcmp($0.baseAddress!, sector.baseAddress!, block) == 0 }
                        }
                        if equal {
                            table.append(index.littleEndian)
                            continue
                        }
                    }
                    let stored = UInt32((written + used) / block)
                    pending.withUnsafeMutableBytes { buffer in
                        buffer.baseAddress!.advanced(by: used).copyMemory(from: sector.baseAddress!, byteCount: block)
                    }
                    lookup[digest] = stored
                    table.append(stored.littleEndian)
                    used += block
                    if used == batch { try flush() }
                }
            }
        }
        try flush()
        try table.withUnsafeBytes { try output.write($0, at: WUX.headerSize) }
        progress(Update(phase: .compress, completed: length, total: length))
    }

    private func stream(_ input: DiscImage, into output: DiskFile?, comparing other: DiscImage?,
                        progress: (Update) -> Void) throws {
        let phase: Update.Phase = other == nil ? .decompress : .verify
        let length = input.info.originalBytes
        let chunk = 2 * 1024 * 1024
        var left = [UInt8](repeating: 0, count: chunk)
        var right = left
        var nextReport = 0
        for offset in stride(from: 0, to: length, by: chunk) {
            try Task.checkCancellation()
            if offset >= nextReport {
                progress(Update(phase: phase, completed: offset, total: length))
                nextReport = offset + max(chunk, length / 1000)
            }
            let count = min(chunk, length - offset)
            try left.withUnsafeMutableBytes { bytes in
                let region = UnsafeMutableRawBufferPointer(rebasing: bytes[..<count])
                try input.read(into: region, at: offset)
                if let other {
                    try right.withUnsafeMutableBytes { expected in
                        try other.read(into: UnsafeMutableRawBufferPointer(rebasing: expected[..<count]), at: offset)
                        guard memcmp(region.baseAddress!, expected.baseAddress!, count) == 0 else {
                            throw ConversionError(tr("Prüfung fehlgeschlagen. Die Daten ab Byte %@ weichen ab.", offset))
                        }
                    }
                } else if let output {
                    try output.write(UnsafeRawBufferPointer(region), at: offset)
                }
            }
        }
        progress(Update(phase: phase, completed: length, total: length))
    }
}
