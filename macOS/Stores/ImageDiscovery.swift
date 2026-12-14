import Foundation

/// Expands each selection in place. Only regular image files are returned.
/// Directory traversal and filesystem metadata reads run outside the UI actor.
struct ImageDiscovery: Sendable {
    struct Issue: Sendable {
        let url: URL
        let message: String
    }

    private(set) var files: [URL] = []
    private(set) var roots: [URL] = []
    private(set) var folders = Set<URL>()
    // Keep explicit selections even when a parent folder was selected first.
    private(set) var directPaths = Set<String>()
    private(set) var issues: [Issue] = []

    static func scan(_ inputs: [URL], extensions: Set<String> = ["wud", "wux"]) -> Self {
        var result = Self()
        var visited = Set<String>()
        for input in inputs where input.isFileURL {
            if Task.isCancelled { break }
            let root = input.resolvingSymlinksInPath()
            do {
                let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values.isDirectory == true {
                    result.roots.append(root)
                    result.collect(in: root, visited: &visited, extensions: extensions)
                } else if values.isRegularFile == true && extensions.contains(root.pathExtension.lowercased()) {
                    result.directPaths.insert(root.standardizedFileURL.path)
                    result.files.append(root)
                }
            } catch {
                result.issues.append(Issue(url: input, message: error.localizedDescription))
            }
        }
        var seen = Set<String>()
        result.files.removeAll { !seen.insert($0.standardizedFileURL.path).inserted }
        return result
    }

    private mutating func collect(in root: URL, visited: inout Set<String>, extensions: Set<String>) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var folders = [root]
        var matches: [URL] = []
        while let folder = folders.popLast() {
            if Task.isCancelled { return }
            guard visited.insert(folder.standardizedFileURL.path).inserted else { continue }
            do {
                let children = try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: Array(keys), options: []
                )
                self.folders.insert(folder)
                for child in children {
                    if Task.isCancelled { return }
                    do {
                        let values = try child.resourceValues(forKeys: keys)
                        // Never leave the selected tree or follow links back to a parent.
                        guard values.isSymbolicLink != true else { continue }
                        // Directory listings may use /private/var for a root selected under /var.
                        // Preserve the spelling of the parent when building each child path.
                        if values.isDirectory == true {
                            folders.append(folder.appendingPathComponent(child.lastPathComponent, isDirectory: true))
                        } else if values.isRegularFile == true && extensions.contains(child.pathExtension.lowercased()) {
                            matches.append(folder.appendingPathComponent(child.lastPathComponent, isDirectory: false))
                        }
                    } catch {
                        issues.append(Issue(url: child, message: error.localizedDescription))
                    }
                }
            } catch {
                issues.append(Issue(url: folder, message: error.localizedDescription))
            }
        }
        files += matches.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

/// Plans and creates directories using path components from the original scan.
/// No filesystem changes are made while the user is still choosing a target.
struct OutputTree: Sendable {
    let root: URL
    let destination: URL

    static func components(for folder: URL, root: URL?, destination: URL?) -> [String] {
        guard let root, let destination else { return [] }
        let parts = folder.pathComponents
        let base = root.pathComponents
        guard parts.starts(with: base) else { return [] }
        // If the user picks the source itself, don't duplicate its name.
        let includeRoot = base.count > 1 && base != destination.pathComponents
        return Array(parts.dropFirst(base.count - (includeRoot ? 1 : 0)))
    }

    func recreate(_ folders: Set<URL>) throws -> Int {
        let base = root.pathComponents
        let target = destination.pathComponents
        var failures = 0
        for folder in folders {
            try Task.checkCancellation()
            let path = folder.pathComponents
            guard path.starts(with: base) else { continue }
            // Never mirror a nested destination into itself.
            if target.count > base.count && path.starts(with: target) { continue }
            do {
                try ensureDirectory(for: folder)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
            }
        }
        return failures
    }

    func ensureDirectory(for sourceFolder: URL) throws {
        let parts = Self.components(for: sourceFolder, root: root, destination: destination)
        var current = destination
        let manager = FileManager.default
        for name in parts {
            try Task.checkCancellation()
            current.appendPathComponent(name, isDirectory: true)
            // Check each component separately so existing links cannot redirect output.
            do {
                try manager.createDirectory(at: current, withIntermediateDirectories: false)
            } catch {
                let attributes = try manager.attributesOfItem(atPath: current.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                    throw ConversionError(tr("Der Zielpfad „%@“ ist kein regulärer Ordner.", current.path))
                }
            }
        }
    }
}
