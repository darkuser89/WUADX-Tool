import CryptoKit
import Darwin
import Foundation

/// One ZArchive handle belongs to a single synchronous operation.
private final class WUAReader {
    struct Node {
        let handle: UInt32
        let name: String
        let length: Int    // -1 for a directory
    }
    let raw: OpaquePointer

    init(_ url: URL) throws {
        guard let raw = url.withUnsafeFileSystemRepresentation({ wcOpen($0) }) else {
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

    func icon(_ title: Node) throws -> Data? {
        var node = title
        for name in ["meta", "icontex.tga"] {
            var found: Node?
            for index in 0..<wcCount(raw, node.handle) {
                try Task.checkCancellation()
                let item = try child(node.handle, index)
                if item.name.lowercased() == name { found = item; break }
            }
            guard let found else { return nil }
            node = found
        }
        guard (18...1_048_576).contains(node.length), wcSelect(raw, node.handle) else { return nil }
        var data = Data(count: node.length)
        guard data.withUnsafeMutableBytes({ wcRead(raw, 0, $0.baseAddress, $0.count) }) else { return nil }
        return data
    }
}

struct WUAExtractor: Sendable {
    struct Status: Sendable {
        let phase: String
        let fraction: Double
    }

    let source: URL
    let directory: URL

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
               let data = try? reader.icon(title) { return (labels, data) }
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
            try Task.checkCancellation()
            let size = min(buffer.count, length - 48 - offset)
            try buffer.withUnsafeMutableBytes { bytes in
                let part = UnsafeMutableRawBufferPointer(rebasing: bytes[..<size])
                try file.read(into: part, at: offset)
                hash.update(bufferPointer: UnsafeRawBufferPointer(part))
            }
            offset += size
            if offset >= next {
                progress(Status(phase: tr("Archiv prüfen"), fraction: 0.25 * Double(offset) / Double(length)))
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
        try Task.checkCancellation()
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey]
        let original = try source.resourceValues(forKeys: keys)
        let file = try DiskFile(source)
        progress(Status(phase: tr("Archiv prüfen"), fraction: 0))
        try verifyArchive(file, progress: progress)
        try Task.checkCancellation()
        let reader = try WUAReader(source)
        let titles = try reader.titles()
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).part", isDirectory: true)
        var total = 0
        func walk(_ node: WUAReader.Node, _ parent: URL, _ depth: Int, write: Bool) throws {
            try Task.checkCancellation()
            guard depth <= 128 else { throw ConversionError(tr("Zu viele verschachtelte Unterordner.")) }
            let url = parent.appendingPathComponent(node.name, isDirectory: node.length < 0)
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
        var buffer = [UInt8](repeating: 0, count: 512 * 1024)
        var check = buffer
        var done = 0
        var next = 0
        func extract(_ node: WUAReader.Node, to url: URL) throws {
            guard wcSelect(reader.raw, node.handle) else { throw ConversionError(tr("Dateieintrag fehlt.")) }
            let output = try DiskFile(url, create: true)
            var offset = 0
            while offset < node.length {
                try Task.checkCancellation()
                let size = min(buffer.count, node.length - offset)
                try buffer.withUnsafeMutableBytes { bytes in
                    let part = UnsafeMutableRawBufferPointer(rebasing: bytes[..<size])
                    guard wcRead(reader.raw, UInt64(offset), part.baseAddress, size) else {
                        throw ConversionError(tr("Fehler beim Entpacken von „%@“.", node.name))
                    }
                    try output.write(UnsafeRawBufferPointer(part), at: offset)
                    try check.withUnsafeMutableBytes { bytes in
                        let copy = UnsafeMutableRawBufferPointer(rebasing: bytes[..<size])
                        try output.read(into: copy, at: offset)
                        guard memcmp(part.baseAddress!, copy.baseAddress!, size) == 0 else {
                            throw ConversionError(tr("Prüfung von „%@“ fehlgeschlagen.", node.name))
                        }
                    }
                }
                offset += size
                done += size
                if done >= next {
                    progress(Status(phase: tr("Entpacken und prüfen"), fraction: 0.25 + 0.75 * Double(done) / Double(total)))
                    next = done + max(524288, total / 750)
                }
            }
            guard try output.length() == node.length else { throw ConversionError(tr("Dateigröße stimmt nicht.")) }
            try output.finish()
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
        for title in titles { try walk(title, staging, 0, write: true) }
        try Task.checkCancellation()
        try RestoredTitleFolders.rename(in: staging, roots: titles.map(\.name), archive: source)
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
            try Task.checkCancellation()
            let suffix = index == 1 ? "" : " \(index)"
            let output = directory.appendingPathComponent(name + suffix, isDirectory: true)
            if manager.fileExists(atPath: output.path) { index += 1; continue }
            try DiskFile.publish(staging, to: output)
            published = true
            progress(Status(phase: tr("Geprüft"), fraction: 1))
            return output
        }
    }

    private static func makeFolder(_ url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { mkdir($0!, 0o700) }
        guard result == 0 else { throw DiskFile.failure(url, errno) }
    }
}
