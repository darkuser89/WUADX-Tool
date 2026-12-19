import CryptoKit
import Darwin
import Foundation

// The native reader reports both format failures and I/O failures via
// null/false. Preserve an actual system error without reusing stale errno.
enum ArchiveInput {
    static func open(_ url: URL) throws -> OpaquePointer? {
        try url.withUnsafeFileSystemRepresentation { path in
            errno = 0
            let reader = wcOpen(path)
            let code = errno
            if reader == nil && code != 0 { throw DiskFile.failure(url, code) }
            return reader
        }
    }

    static func read(_ reader: OpaquePointer, from url: URL, at offset: Int,
                     into buffer: UnsafeMutableRawPointer?, count: Int) throws -> Bool {
        errno = 0
        let ok = wcRead(reader, UInt64(offset), buffer, count)
        let code = errno
        if !ok && code != 0 { throw DiskFile.failure(url, code) }
        return ok
    }
}

/// One ZArchive handle belongs to a single synchronous operation.
private final class WUAReader {
    struct Node {
        let handle: UInt32
        let name: String
        let length: Int    // -1 for a directory
    }
    let raw: OpaquePointer
    let source: URL

    init(_ url: URL) throws {
        source = url
        guard let raw = try ArchiveInput.open(url) else {
            throw ConversionError(tr("Ungültiges oder beschädigtes WUA-Archiv."))
        }
        self.raw = raw
    }

    deinit { wcClose(raw) }

    func child(_ parent: UInt32, _ index: UInt32) throws -> Node {
        var handle: UInt32 = 0
        var length: Int64 = 0
        var buffer = [CChar](repeating: 0, count: 256)
        let valid = buffer.withUnsafeMutableBufferPointer { bytes in
            wcChild(raw, parent, index, &handle, bytes.baseAddress, bytes.count, &length)
        }
        guard valid, let name = buffer.withUnsafeBufferPointer({ String(validatingCString: $0.baseAddress!) }),
              !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0x2F), !name.utf8.contains(0x5C) else {
            throw ConversionError(tr("Ungültiger Dateiname im Archiv."))
        }
        return Node(handle: handle, name: name, length: Int(length))
    }

    func titles() throws -> [Node] {
        let count = wcCount(raw, 0)
        guard (1...1024).contains(count) else { throw ConversionError(tr("Keine gültige WUA-Titelliste.")) }
        return try (0..<count).map { index in
            let node = try child(0, index)
            let parts = node.name.lowercased().components(separatedBy: "_v")
            guard node.length < 0, parts.count == 2, parts[0].utf8.count == 16,
                  parts[0].allSatisfy(\.isHexDigit), UInt64(parts[0], radix: 16) != nil,
                  UInt16(parts[1]) != nil else { throw ConversionError(tr("Ungültiger WUA-Titelordner.")) }
            return node
        }
    }

    func metadata(_ title: Node, file: String, sizes: ClosedRange<Int>) throws -> Data? {
        var node = title
        for name in ["meta", file] {
            var found: Node?
            for index in 0..<wcCount(raw, node.handle) {
                try WorkControl.checkpoint()
                let item = try child(node.handle, index)
                if item.name.lowercased() == name { found = item; break }
            }
            guard let found else { return nil }
            node = found
        }
        guard sizes.contains(node.length), wcSelect(raw, node.handle) else { return nil }
        var data = Data(count: node.length)
        guard try data.withUnsafeMutableBytes({ bytes in
            try ArchiveInput.read(raw, from: source, at: 0, into: bytes.baseAddress, count: bytes.count)
        }) else { return nil }
        return data
    }
}

struct WUAExtractor: Sendable {
    struct Status: Sendable {
        let phase: String
        let fraction: Double
        var bytes = 0
    }

    let source: URL
    let directory: URL
    var parallelWrites: Bool? = nil

    static func preview(_ source: URL) throws -> (titles: [String], icon: Data?) {
        let reader = try WUAReader(source)
        let titles = try reader.titles()
        let priority = ["00050000": 0, "0005000e": 1, "0005000c": 2]
        let labels = titles.sorted {
            priority[String($0.name.prefix(8)).lowercased(), default: 3] <
                priority[String($1.name.prefix(8)).lowercased(), default: 3]
        }.map { title in
            let id = title.name.lowercased()
            let kind = ["00050000": "Spiel", "0005000e": "Update", "0005000c": "DLC"][String(id.prefix(8))]
            return kind.map { $0 + " " + id.dropFirst(17) } ?? title.name
        }
        for prefix in ["00050000", "0005000e"] {
            if let title = titles.first(where: { $0.name.lowercased().hasPrefix(prefix) }),
               let data = try? reader.metadata(title, file: "icontex.tga", sizes: 18...1_048_576) { return (labels, data) }
        }
        return (labels, nil)
    }

    // The SHA-256 field in the ZArchive footer is zeroed while hashing.
    private func verifyArchive(_ file: DiskFile, progress: (Status) -> Void) throws {
        let length = try file.length()
        guard length > 144 else { throw ConversionError(tr("Die WUA-Datei ist unvollständig.")) }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 2 * 1024 * 1024)
        var offset = 0
        var next = 0
        while offset < length - 48 {
            try WorkControl.checkpoint()
            let size = min(buffer.count, length - 48 - offset)
            try buffer.withUnsafeMutableBytes { bytes in
                let part = UnsafeMutableRawBufferPointer(rebasing: bytes[..<size])
                try file.read(into: part, at: offset)
                hash.update(bufferPointer: UnsafeRawBufferPointer(part))
            }
            offset += size
            if offset >= next {
                progress(Status(phase: tr("Archiv prüfen"), fraction: 0.25 * Double(offset) / Double(length), bytes: offset))
                next = offset + length / 250
            }
        }
        var tail = Data(count: 48)
        try tail.withUnsafeMutableBytes { try file.read(into: $0, at: length - 48) }
        let expected = tail.prefix(32)
        tail.resetBytes(in: 0..<32)
        hash.update(data: tail)
        guard Data(hash.finalize()) == expected else {
            throw ConversionError(tr("Die SHA-256-Prüfsumme stimmt nicht. Das Archiv ist beschädigt oder unvollständig."))
        }
    }

    func run(progress: (Status) -> Void = { _ in }) throws -> URL {
        try WorkControl.checkpoint()
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey]
        let original = try source.resourceValues(forKeys: keys)
        let file = try DiskFile(source)
        progress(Status(phase: tr("Archiv prüfen"), fraction: 0))
        try verifyArchive(file, progress: progress)
        try WorkControl.checkpoint()
        let reader = try WUAReader(source)
        let titles = try reader.titles()
        // Choose names from the checked archive before creating any files.
        // Moving populated title directories is particularly costly on SMB.
        let names = try RestoredTitleFolders.components(roots: titles.map(\.name), archive: source) { root in
            guard let title = titles.first(where: { $0.name == root }) else { return nil }
            return try reader.metadata(title, file: "meta.xml", sizes: 1...2_097_152)
        }
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).part", isDirectory: true)
        var total = 0
        func walk(_ node: WUAReader.Node, _ parent: URL, _ depth: Int, write: Bool) throws {
            try WorkControl.checkpoint()
            guard depth <= 128 else { throw ConversionError(tr("Zu viele verschachtelte Unterordner.")) }
            let component = depth == 0 ? (names[node.name] ?? node.name) : node.name
            let url = parent.appendingPathComponent(component, isDirectory: node.length < 0)
            guard url.path.utf8.count < Int(PATH_MAX) else { throw ConversionError(tr("Der Zielpfad ist zu lang.")) }
            if !write { total += max(0, node.length) }
            if node.length < 0 {
                if write { try Self.makeFolder(url) }
                for index in 0..<wcCount(reader.raw, node.handle) {
                    try walk(reader.child(node.handle, index), url, depth + 1, write: write)
                }
            } else if write {
                try extract(node, to: url)
            }
        }
        let network = parallelWrites ?? DiskFile.isRemote(directory)
        let chunk = 4 * 1024 * 1024
        var buffer = Data(count: chunk)
        var check = Data(count: chunk)
        var pending = [FileJob<Int>]()
        var window = AdaptiveWindow()
        var done = 0
        var next = 0
        func report(_ size: Int) {
            done += size
            if done >= next {
                progress(Status(phase: tr("Entpacken und prüfen"), fraction: 0.25 + 0.75 * Double(done) / Double(total), bytes: done))
                next = done + max(524288, total / 750)
            }
        }
        func extract(_ node: WUAReader.Node, to url: URL) throws {
            guard wcSelect(reader.raw, node.handle) else { throw ConversionError(tr("Dateieintrag fehlt.")) }
            func read(_ bytes: inout Data, at offset: Int, size: Int) throws {
                guard size > 0 else { return }
                try bytes.withUnsafeMutableBytes { part in
                    guard try ArchiveInput.read(reader.raw, from: source, at: offset, into: part.baseAddress, count: size) else {
                        throw ConversionError(tr("Fehler beim Entpacken von „%@“.", node.name))
                    }
                }
            }
            if network && node.length <= chunk {
                // Only the archive worker accesses wcRead. Independent writers
                // can overlap the network round trips for open, verify and sync.
                while pending.count >= window.limit {
                    report(try pending.removeFirst().wait())
                    window.completed()
                }
                try WorkControl.checkpoint()
                var data = Data(count: node.length)
                try read(&data, at: 0, size: node.length)
                pending.append(FileJob { [data] in
                    let output = try DiskFile(url, create: true)
                    var copy = Data(count: data.count)
                    try Self.writeChecked(data, size: data.count, to: output, at: 0, check: &copy)
                    try Self.finish(output, size: data.count)
                    return data.count
                })
                return
            }
            let output = try DiskFile(url, create: true)
            var offset = 0
            while offset < node.length {
                try WorkControl.checkpoint()
                let size = min(chunk, node.length - offset)
                try read(&buffer, at: offset, size: size)
                try Self.writeChecked(buffer, size: size, to: output, at: offset, check: &check)
                offset += size
                report(size)
            }
            try Self.finish(output, size: node.length)
        }

        for title in titles { try walk(title, staging, 0, write: false) }
        guard total > 0 else { throw ConversionError(tr("Das Archiv enthält keine Spieldaten.")) }
        if let free = try? manager.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber,
           free.int64Value > 0, free.int64Value < total {
            throw ConversionError(tr("Zu wenig Speicherplatz. Benötigt werden mindestens %@.", total.formatted(.byteCount(style: .file))))
        }
        try Self.makeFolder(staging)
        var published = false
        defer { if !published { try? manager.removeItem(at: staging) } }
        // Drain every writer before cleanup, including on failure or cancellation.
        defer { for job in pending { _ = try? job.wait() } }
        for title in titles { try walk(title, staging, 0, write: true) }
        while !pending.isEmpty { report(try pending.removeFirst().wait()) }
        try WorkControl.checkpoint()
        let latest = try URL(fileURLWithPath: source.path).resourceValues(forKeys: keys)
        guard original.fileSize == latest.fileSize, original.contentModificationDate == latest.contentModificationDate,
              original.fileResourceIdentifier?.isEqual(latest.fileResourceIdentifier) != false else {
            throw ConversionError(tr("Die WUA-Datei wurde beim Entpacken geändert."))
        }
        var name = source.deletingPathExtension().lastPathComponent
        if name.isEmpty || name.hasPrefix(".") { name = "WUA" }
        while name.utf8.count > 240 { name.removeLast() }
        var index = 1
        while true {
            try WorkControl.checkpoint()
            let suffix = index == 1 ? "" : " \(index)"
            let output = directory.appendingPathComponent(name + suffix, isDirectory: true)
            if manager.fileExists(atPath: output.path) { index += 1; continue }
            try DiskFile.publish(staging, to: output)
            published = true
            progress(Status(phase: tr("Geprüft"), fraction: 1))
            return output
        }
    }

    private static func writeChecked(_ data: Data, size: Int, to output: DiskFile, at offset: Int,
                                     check: inout Data) throws {
        guard size > 0 else { return }
        try data.withUnsafeBytes { bytes in
            try output.write(UnsafeRawBufferPointer(rebasing: bytes[..<size]), at: offset)
            try check.withUnsafeMutableBytes { copy in
                try output.read(into: UnsafeMutableRawBufferPointer(rebasing: copy[..<size]), at: offset)
                guard memcmp(bytes.baseAddress!, copy.baseAddress!, size) == 0 else {
                    throw ConversionError(tr("Prüfung von „%@“ fehlgeschlagen.", output.url.lastPathComponent))
                }
            }
        }
    }

    private static func finish(_ output: DiskFile, size: Int) throws {
        guard try output.length() == size else { throw ConversionError(tr("Dateigröße stimmt nicht.")) }
        try output.finish()
    }

    private static func makeFolder(_ url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { mkdir($0!, 0o700) }
        guard result == 0 else { throw DiskFile.failure(url, errno) }
    }
}
