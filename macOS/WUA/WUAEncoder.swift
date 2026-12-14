import Foundation

struct WUAEncoder {
    struct Member {
        let url: URL
        let path: String
        let length: Int?
    }

    struct Status: Sendable {
        let checking: Bool
        let bytes: Int
        let total: Int
        var fraction: Double { Double(bytes) / Double(max(1, total)) }
        var phase: String { checking ? tr("Überprüfen") : tr("Archiv erstellen") }
    }

    let plan: WUAPlan
    let destination: URL

    private func manifest() throws -> [Member] {
        var members = [Member]()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        func collect(_ folder: URL, _ prefix: String) throws {
            try Task.checkCancellation()
            members.append(Member(url: folder, path: prefix, length: nil))
            let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = child.lastPathComponent
                if name == ".DS_Store" || name.hasPrefix("._") { continue }
                let properties = try child.resourceValues(forKeys: keys)
                guard properties.isSymbolicLink != true, !name.contains("\\") else {
                    throw ConversionError(tr("Link oder ungültiger Dateiname im Spielordner: %@", name))
                }
                let path = prefix + "/" + name
                if properties.isDirectory == true { try collect(child, path) }
                else if properties.isRegularFile == true, let size = properties.fileSize {
                    members.append(Member(url: child, path: path, length: size))
                } else { throw ConversionError(tr("Nicht lesbare Datei: %@", path)) }
            }
        }

        for title in plan.titles {
            let current = try WiiTitle(folder: title.folder)
            guard current.archiveRoot == title.archiveRoot, current.region == title.region else {
                throw ConversionError(tr("Titeldaten wurden geändert. Bitte neu einlesen."))
            }
            members.append(Member(url: title.folder, path: title.archiveRoot, length: nil))
            for name in ["code", "content", "meta"] {
                let folder = title.folder.appendingPathComponent(name, isDirectory: true)
                guard !destination.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents
                    .starts(with: folder.resolvingSymlinksInPath().pathComponents) else {
                    throw ConversionError(tr("Bitte einen Zielordner außerhalb von code, content und meta wählen."))
                }
                try collect(folder, title.archiveRoot + "/" + name)
            }
        }
        return members
    }

    func run(progress: (Status) -> Void = { _ in }) throws -> Int {
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw DiskFile.failure(destination, EEXIST)
        }
        let members = try manifest()
        let total = members.reduce(0) { $0 + ($1.length ?? 0) }
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).part")
        let output = try DiskFile(temp, create: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: temp) } }
        guard let writer = wcCreate(output.descriptor) else { throw ConversionError(tr("Archiv konnte nicht angelegt werden.")) }
        defer { wcDestroy(writer) }
        func writeIssue() -> ConversionError {
            let code = wcError(writer)
            return code != 0 ? DiskFile.failure(destination, code) : ConversionError(tr("Fehler beim Schreiben des Archivs."))
        }
        var block = [UInt8](repeating: 0, count: 512 * 1024)
        var check = block

        // Verify the complete tree and every original byte through ZArchive's reader.
        func transfer(reader: OpaquePointer?) throws {
            var completed = 0
            var next = 0
            progress(Status(checking: reader != nil, bytes: 0, total: total))
            for member in members {
                try Task.checkCancellation()
                if let reader {
                    guard wcLookup(reader, member.path, member.length == nil, UInt64(member.length ?? 0)) else {
                        throw ConversionError(tr("Eintrag fehlt oder hat eine falsche Größe: %@", member.path))
                    }
                } else if !wcBegin(writer, member.path, member.length == nil) {
                    throw ConversionError(tr("Eintrag kann nicht angelegt werden: %@", member.path))
                }
                guard let size = member.length else { continue }
                let source = try DiskFile(member.url)
                guard try source.length() == size else { throw ConversionError(tr("Größe geändert: %@", member.path)) }
                var offset = 0
                while offset < size {
                    try Task.checkCancellation()
                    let length = min(size - offset, block.count)
                    try block.withUnsafeMutableBytes { buffer in
                        let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[..<length])
                        try source.read(into: slice, at: offset)
                        if let reader {
                            try check.withUnsafeMutableBytes { other in
                                guard wcRead(reader, UInt64(offset), other.baseAddress, length),
                                      memcmp(other.baseAddress!, slice.baseAddress!, length) == 0 else {
                                    throw ConversionError(tr("Prüfung fehlgeschlagen: %@", member.path))
                                }
                            }
                        } else if !wcAppend(writer, slice.baseAddress, length) { throw writeIssue() }
                    }
                    offset += length
                    completed += length
                    if completed >= next {
                        progress(Status(checking: reader != nil, bytes: completed, total: total))
                        next = completed + max(524288, total / 1000)
                    }
                }
            }
            progress(Status(checking: reader != nil, bytes: total, total: total))
        }

        try transfer(reader: nil)
        try Task.checkCancellation()
        guard wcFinish(writer) else { throw writeIssue() }
        let length = try output.length()
        try output.finish()
        guard let reader = temp.withUnsafeFileSystemRepresentation({ wcOpen($0) }) else {
            throw ConversionError(tr("Das neue Archiv konnte nicht geöffnet werden."))
        }
        defer { wcClose(reader) }
        try transfer(reader: reader)
        try Task.checkCancellation()
        try output.publish(to: destination)
        published = true
        return length
    }
}
