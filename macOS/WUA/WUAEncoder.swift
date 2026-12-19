import Foundation

struct WUAEncoder {
    struct Member: Sendable {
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
    var prefetchFiles: Bool? = nil

    private func manifest() throws -> [Member] {
        var members = [Member]()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        func collect(_ folder: URL, _ prefix: String) throws {
            try WorkControl.checkpoint()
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
            guard current.archiveRoot == title.archiveRoot, current.region == title.region,
                  current.productCode == title.productCode, current.hasContentFolder == title.hasContentFolder else {
                throw ConversionError(tr("Titeldaten wurden geändert. Bitte neu einlesen."))
            }
            members.append(Member(url: title.folder, path: title.archiveRoot, length: nil))
            for name in ["code", "content", "meta"] {
                let folder = title.folder.appendingPathComponent(name, isDirectory: true)
                guard !destination.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents
                    .starts(with: folder.resolvingSymlinksInPath().pathComponents) else {
                    throw ConversionError(tr("Bitte einen Zielordner außerhalb von code, content und meta wählen."))
                }
                let path = title.archiveRoot + "/" + name
                if name == "content" && !current.hasContentFolder {
                    // Emit and verify an empty directory in the archive only.
                    members.append(Member(url: folder, path: path, length: nil))
                } else {
                    try collect(folder, path)
                }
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
        let prefetch = prefetchFiles ?? plan.titles.contains { DiskFile.isRemote($0.folder) }
        var block = [UInt8](repeating: 0, count: 2 * 1024 * 1024)
        var check = block

        // Verify the complete tree and every original byte through ZArchive's reader.
        func transfer(reader: OpaquePointer?) throws {
            var completed = 0
            var next = 0
            progress(Status(checking: reader != nil, bytes: 0, total: total))
            // Read a few independent NAS files ahead, in both passes. Preserve
            // archive order and stream large members with constant memory.
            var pending = [Int: FileJob<Data>]()
            defer { for job in pending.values { _ = try? job.wait() } }
            var upcoming = 0
            var window = AdaptiveWindow()
            for (index, member) in members.enumerated() {
                try WorkControl.checkpoint()
                while prefetch && upcoming < members.count && upcoming < index + window.limit {
                    let key = upcoming
                    upcoming += 1
                    let item = members[key]
                    guard let size = item.length, size <= block.count else { continue }
                    pending[key] = FileJob {
                        let source = try DiskFile(item.url)
                        guard try source.length() == size else { throw ConversionError(tr("Größe geändert: %@", item.path)) }
                        var bytes = Data(count: size)
                        try bytes.withUnsafeMutableBytes { try source.read(into: $0, at: 0) }
                        return bytes
                    }
                }
                try WorkControl.checkpoint()
                if let reader {
                    guard wcLookup(reader, member.path, member.length == nil, UInt64(member.length ?? 0)) else {
                        throw ConversionError(tr("Eintrag fehlt oder hat eine falsche Größe: %@", member.path))
                    }
                } else if !wcBegin(writer, member.path, member.length == nil) {
                    throw ConversionError(tr("Eintrag kann nicht angelegt werden: %@", member.path))
                }
                guard let size = member.length else { continue }
                let loaded = try pending.removeValue(forKey: index)?.wait()
                if loaded != nil { window.completed() }
                let source = loaded == nil ? try DiskFile(member.url) : nil
                if let source, try source.length() != size { throw ConversionError(tr("Größe geändert: %@", member.path)) }
                var offset = 0
                while offset < size {
                    try WorkControl.checkpoint()
                    let length = min(size - offset, block.count)
                    func transferBytes(_ slice: UnsafeRawBufferPointer) throws {
                        if let reader {
                            try check.withUnsafeMutableBytes { other in
                                guard try ArchiveInput.read(reader, from: temp, at: offset, into: other.baseAddress, count: length),
                                      memcmp(other.baseAddress!, slice.baseAddress!, length) == 0 else {
                                    throw ConversionError(tr("Prüfung fehlgeschlagen: %@", member.path))
                                }
                            }
                        } else if !wcAppend(writer, slice.baseAddress, length) { throw writeIssue() }
                    }
                    if let loaded {
                        try loaded.withUnsafeBytes(transferBytes)
                    } else if let source {
                        try block.withUnsafeMutableBytes { buffer in
                            let slice = UnsafeMutableRawBufferPointer(rebasing: buffer[..<length])
                            try source.read(into: slice, at: offset)
                            try transferBytes(UnsafeRawBufferPointer(slice))
                        }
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
        try WorkControl.checkpoint()
        guard wcFinish(writer) else { throw writeIssue() }
        let length = try output.length()
        try output.finish()
        // Release the reader before renaming the archive on a network share.
        do {
            guard let reader = try ArchiveInput.open(temp) else {
                throw ConversionError(tr("Das neue Archiv konnte nicht geöffnet werden."))
            }
            defer { wcClose(reader) }
            try transfer(reader: reader)
        }
        try WorkControl.checkpoint()
        for title in plan.titles where !title.hasContentFolder {
            guard try !WiiTitle(folder: title.folder).hasContentFolder else {
                throw ConversionError(tr("Titeldaten wurden geändert. Bitte neu einlesen."))
            }
        }
        try WorkControl.checkpoint()
        try output.publish(to: destination)
        published = true
        return length
    }
}
