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
        var stored: UInt32 = 0
        var buffer = [UInt8](repeating: 0, count: block)
        var previous = buffer
        var cached: UInt32?
        var nextReport = 0
        for i in 0..<count {
            try Task.checkCancellation()
            let offset = i * block
            if offset >= nextReport {
                progress(Update(phase: .compress, completed: offset, total: length))
                nextReport = offset + max(block, length / 1000)
            }
            let used = min(block, length - offset)
            try buffer.withUnsafeMutableBytes { bytes in
                try input.file.read(into: UnsafeMutableRawBufferPointer(rebasing: bytes[..<used]), at: offset)
                if used < block { bytes[used...].initializeMemory(as: UInt8.self, repeating: 0) }
            }
            let digest = SHA256.hash(data: buffer)
            if let index = lookup[digest] {
                // Equality is always checked, even if the final verification is disabled.
                if cached != index {
                    try previous.withUnsafeMutableBytes {
                        try output.read(into: $0, at: start + Int(index) * block)
                    }
                    cached = index
                }
                if previous == buffer {
                    table.append(index.littleEndian)
                    continue
                }
            }
            try buffer.withUnsafeBytes { try output.write($0, at: start + Int(stored) * block) }
            lookup[digest] = stored
            table.append(stored.littleEndian)
            stored += 1
        }
        try table.withUnsafeBytes { try output.write($0, at: WUX.headerSize) }
        progress(Update(phase: .compress, completed: length, total: length))
    }

    private func stream(_ input: DiscImage, into output: DiskFile?, comparing other: DiscImage?,
                        progress: (Update) -> Void) throws {
        let phase: Update.Phase = other == nil ? .decompress : .verify
        let length = input.info.originalBytes
        let chunk = 1024 * 1024 + 19 // Cross sector boundaries during verification.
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
