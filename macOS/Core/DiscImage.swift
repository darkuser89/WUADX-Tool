import Foundation

enum WUX {
    static let signature: [UInt8] = [0x57, 0x55, 0x58, 0x30, 0x2e, 0xd0, 0x99, 0x10]
    static let headerSize = 32
    static let sectorSize = 0x8000
    static let maxBytes = 64 * 1024 * 1024 * 1024
    static let maxEntries = 16 * 1024 * 1024

    static func dataOffset(entries: Int, sector: Int) -> Int {
        let end = headerSize + entries * MemoryLayout<UInt32>.size
        return ((end + sector - 1) / sector) * sector
    }

    // WUX v1 follows the original MSVC struct layout, including both padding gaps.
    static func header(length: Int) -> [UInt8] {
        var bytes = signature + Array(repeating: UInt8(0), count: headerSize - signature.count)
        bytes.withUnsafeMutableBytes {
            $0.storeBytes(of: UInt32(sectorSize).littleEndian, toByteOffset: 8, as: UInt32.self)
            $0.storeBytes(of: UInt64(length).littleEndian, toByteOffset: 16, as: UInt64.self)
        }
        return bytes
    }
}

struct ImageInfo: Codable, Sendable, Equatable {
    let compressed: Bool
    let diskBytes: Int
    let originalBytes: Int

    var action: String { compressed ? tr("Dekomprimieren") : tr("Komprimieren") }
    var outputExtension: String { compressed ? "wud" : "wux" }

    func destination(for source: URL, in directory: URL) -> URL {
        let name = source.deletingPathExtension().lastPathComponent
        return directory.appendingPathComponent(name).appendingPathExtension(outputExtension)
    }
}

struct DiscImage {
    let file: DiskFile
    let info: ImageInfo
    private let sector: Int
    private let start: Int
    private let table: [UInt32]

    init(_ url: URL, raw: Bool = false) throws {
        let handle = try DiskFile(url)
        file = handle
        let size = try handle.length()
        guard size >= WUX.headerSize else { throw ConversionError(tr("Die Datei ist kürzer als 32 Byte.")) }
        var header = [UInt8](repeating: 0, count: WUX.headerSize)
        try header.withUnsafeMutableBytes { try handle.read(into: $0, at: 0) }
        guard !raw && header.starts(with: WUX.signature) else {
            if !raw && (url.pathExtension.lowercased() == "wux" || header.starts(with: WUX.signature.prefix(4))) {
                throw ConversionError(tr("Die WUX-Kennung ist ungültig."))
            }
            guard size <= WUX.maxBytes else { throw ConversionError(tr("Das Abbild ist größer als 64 GiB.")) }
            info = ImageInfo(compressed: false, diskBytes: size, originalBytes: size)
            sector = 0
            start = 0
            table = []
            return
        }

        let block = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
        let length = header.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self)) }
        guard (256..<0x10000000).contains(block), (32...UInt64(WUX.maxBytes)).contains(length) else {
            throw ConversionError(tr("Ungültige WUX-Sektorgröße oder Abbildgröße außerhalb von 32 Byte bis 64 GiB."))
        }
        guard header[24..<28].allSatisfy({ $0 == 0 }) else {
            throw ConversionError(tr("Diese WUX-Erweiterungen werden nicht unterstützt."))
        }
        let count = (Int(length) + block - 1) / block
        let base = WUX.dataOffset(entries: count, sector: block)
        guard count <= WUX.maxEntries, size >= base + block else {
            throw ConversionError(tr("Die WUX-Sektortabelle ist zu groß oder die Datei ist unvollständig."))
        }
        var entries = [UInt32](repeating: 0, count: count)
        try entries.withUnsafeMutableBytes { try handle.read(into: $0, at: WUX.headerSize) }
        let available = (size - base) / block
        for i in entries.indices {
            entries[i] = UInt32(littleEndian: entries[i])
            guard entries[i] < available else { throw ConversionError(tr("Ungültiger Verweis in Sektor %@.", i)) }
        }
        info = ImageInfo(compressed: true, diskBytes: size, originalBytes: Int(length))
        sector = block
        start = base
        table = entries
    }

    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: Int) throws {
        guard offset >= 0, offset <= info.originalBytes, buffer.count <= info.originalBytes - offset else {
            throw ConversionError(tr("Unerwartetes Dateiende in „%@“.", file.url.lastPathComponent))
        }
        guard info.compressed else { return try file.read(into: buffer, at: offset) }
        var done = 0
        while done < buffer.count {
            let position = offset + done
            let intra = position % sector
            let index = Int(table[position / sector])
            let remaining = buffer.count - done
            var count = min(sector - intra, remaining)
            // Collapse adjacent physical sectors into a single pread. A run
            // of identical logical sectors needs only one physical read.
            if intra == 0 && done >= sector && table[position / sector - 1] == table[position / sector] {
                let target = buffer.baseAddress!.advanced(by: done)
                target.copyMemory(from: target.advanced(by: -sector), byteCount: count)
                done += count
                continue
            }
            var next = position / sector + 1
            while count < remaining && table[next] == table[next - 1] + 1 {
                count += min(sector, remaining - count)
                next += 1
            }
            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[done..<(done + count)])
            try file.read(into: slice, at: start + index * sector + intra)
            done += count
        }
    }
}
