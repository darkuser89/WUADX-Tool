import AppKit
import Observation
import Darwin

/// A one-run choice, separate for each mode. A cleanup warning must never make
/// a verified output look like a failed conversion or trigger another run.
@Observable @MainActor
final class SourceCleanup {
    enum Mode { case keep, trash, delete }
    var mode: Mode = .keep
    private(set) var deleted = 0
    @ObservationIgnored var confirmDeletion: ([URL]) -> Bool = { SourceCleanup.showDeletionAlert($0) }
    private(set) var moved = 0
    private(set) var warnings = [String]()
    @ObservationIgnored var trash: TrashAction = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    private static func showDeletionAlert(_ sources: [URL]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr("Originale endgültig löschen?")
        alert.informativeText = tr("Nach erfolgreicher Prüfung löscht die App die folgenden Originale direkt und ohne Papierkorb. Das lässt sich nicht rückgängig machen. Anzahl: %@", sources.count)
        let list = NSTextView.scrollableTextView()
        list.frame.size = NSSize(width: 440, height: min(185, 48 + CGFloat(sources.count) * 24))
        list.borderType = .bezelBorder
        if let text = list.documentView as? NSTextView {
            text.isEditable = false
            text.textContainerInset = NSSize(width: 5, height: 6)
            text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            text.string = sources.map(\.path).joined(separator: "\n\n")
        }
        alert.accessoryView = list
        alert.addButton(withTitle: tr("Abbrechen")).keyEquivalent = "\r"
        alert.addButton(withTitle: tr("Endgültig löschen")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    // Discovery resolves selected aliases. Never send the target of an
    // explicitly dropped symbolic link (or its children) for cleanup.
    @ObservationIgnored private var protectedRoots = Set<URL>()

    func added(_ urls: [URL]) {
        mode = .keep
        for url in urls where url.isFileURL {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                protectedRoots.insert(url.resolvingSymlinksInPath())
            }
        }
    }

    /// nil means the user cancelled the batch. Keep and Trash never grant deletion.
    func begin(sources: [URL], verified: Bool = true) -> CleanupAction? {
        defer { mode = .keep }
        guard verified, mode != .keep else { return .keep }
        let roots = protectedRoots.map { $0.standardizedFileURL.pathComponents }
        let allowed = Set(sources.filter { url in
            !roots.contains { url.standardizedFileURL.pathComponents.starts(with: $0) }
        })
        if mode == .delete {
            guard confirmDeletion(sources) else { return nil }
            return .delete(allowed)
        }
        return .trash { [trash] url in
            guard allowed.contains(url) else {
                throw ConversionError(tr("Link oder nicht unterstützter Dateityp."))
            }
            try trash(url)
        }
    }

    func record(_ report: CleanupReport) {
        moved += report.moved
        deleted += report.deleted
        warnings += report.warnings
    }

    func reset() {
        mode = .keep
        protectedRoots.removeAll()
        moved = 0
        deleted = 0
        warnings = []
    }
}

typealias TrashAction = @Sendable (URL) throws -> Void

enum CleanupAction: Sendable {
    case keep
    case trash(TrashAction)
    case delete(Set<URL>)
}

struct CleanupReport: Sendable {
    var deleted = 0
    var moved = 0
    var warnings = [String]()
}

struct VerifiedJob<Value: Sendable>: Sendable {
    let value: Value
    let report: CleanupReport
}

/// The workers return only after verification and exclusive publication.
/// Snapshot errors disable cleanup without blocking conversion.
enum SourceCleanupJob {
    enum Sources {
        case file(URL)
        case titles([URL])
    }

    static func run<Value: Sendable>(_ sources: Sources, action: CleanupAction,
                                     operation: () throws -> (Value, URL)) throws -> VerifiedJob<Value> {
        if case .keep = action {
            return VerifiedJob(value: try operation().0, report: CleanupReport())
        }
        let urls: [URL]
        let folders: Bool
        switch sources {
        case .file(let url): urls = [url]; folders = false
        case .titles(let titles): urls = titles; folders = true
        }
        let before = Result { try urls.map { try snapshot($0, folder: folders) } }
        try Task.checkCancellation()
        let (value, output) = try operation()
        var report = CleanupReport()
        do {
            try Task.checkCancellation()
            let originals = try before.get()
            let result = try Stamp(output)
            let path = output.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            // Check every member before removing any part of a game.
            for (url, saved) in zip(urls, originals) {
                if case .delete(let allowed) = action, !allowed.contains(url) {
                    throw ConversionError(tr("Link oder nicht unterstützter Dateityp."))
                }
                guard !path.starts(with: url.resolvingSymlinksInPath().standardizedFileURL.pathComponents),
                      saved == (try snapshot(url, folder: folders)) else {
                    throw ConversionError(tr("Quelle geändert oder Ausgabe im Quellordner."))
                }
            }
            for (url, saved) in zip(urls, originals) {
                try Task.checkCancellation()
                guard try Stamp(output) == result, try Stamp(url) == saved[""] else {
                    throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
                }
                switch action {
                case .keep: break
                case .trash(let trash):
                    try trash(url)
                    report.moved += 1
                case .delete:
                    try deleteOriginal(url, snapshot: saved)
                    report.deleted += 1
                }
            }
        } catch {
            let reason = error is CancellationError ? tr("Abbrechen") : error.localizedDescription
            for source in urls.dropFirst(report.moved + report.deleted) {
                report.warnings.append("\(source.path)\n\(reason)")
            }
        }
        return VerifiedJob(value: value, report: report)
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let type: mode_t
        let size: off_t
        let modified: timespec
        let changed: timespec

        init(_ url: URL) throws {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ lstat($0!, &info) }) == 0 else {
                throw DiskFile.failure(url, errno)
            }
            try self.init(info)
        }

        init(_ info: stat) throws {
            device = info.st_dev
            inode = info.st_ino
            type = info.st_mode & S_IFMT
            size = info.st_size
            modified = info.st_mtimespec
            changed = info.st_ctimespec
            guard type == S_IFREG || type == S_IFDIR else {
                throw ConversionError(tr("Link oder nicht unterstützter Dateityp."))
            }
        }

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.device == b.device && a.inode == b.inode && a.type == b.type && a.size == b.size &&
            a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec &&
            a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }
    }

    // Never recursively remove an open-ended directory. Work relative to pinned
    // directories, recheck each entry, and only remove directories once empty.
    private static func deleteOriginal(_ url: URL, snapshot: [String: Stamp]) throws {
        let parent = url.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw DiskFile.failure(parent, errno) }
        defer { close(fd) }
        let children = Dictionary(grouping: snapshot.keys.filter { !$0.isEmpty }) { key in
            String(key.prefix(upTo: key.lastIndex(of: "/")!))
        }
        func remove(_ path: String, from directory: Int32, at item: URL) throws {
            let name = item.lastPathComponent
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw DiskFile.failure(item, errno)
            }
            guard let saved = snapshot[path], try Stamp(info) == saved else {
                throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
            }
            let folder = saved.type == S_IFDIR
            if folder {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw DiskFile.failure(item, errno) }
                defer { close(child) }
                guard fstat(child, &info) == 0, try Stamp(info) == saved else {
                    throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
                }
                for key in children[path] ?? [] {
                    let childURL = item.appendingPathComponent(String(key.dropFirst(path.count + 1)))
                    try remove(key, from: child, at: childURL)
                }
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_dev == saved.device, info.st_ino == saved.inode else {
                    throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
                }
            }
            guard unlinkat(directory, name, folder ? AT_REMOVEDIR : 0) == 0 else {
                throw DiskFile.failure(item, errno)
            }
        }
        try Task.checkCancellation()
        try remove("", from: fd, at: url)
    }

    private static func snapshot(_ url: URL, folder: Bool) throws -> [String: Stamp] {
        let root = try Stamp(url)
        guard root.type == (folder ? S_IFDIR : S_IFREG) else {
            throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
        }
        var contents = ["": root]
        guard folder else { return contents }
        var pending: [(URL, String)] = [(url, "")]
        while let (directory, prefix) = pending.popLast() {
            try Task.checkCancellation()
            for item in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let stamp = try Stamp(item)
                let name = item.lastPathComponent
                // Finder metadata is not part of a title. Other unarchived
                // content, including sidecars and links, blocks the entire group.
                let metadata = name == ".DS_Store" && stamp.type == S_IFREG
                guard stamp.device == root.device, !name.hasPrefix("._"),
                      name != ".DS_Store" || metadata,
                      metadata || !prefix.isEmpty || (["code", "content", "meta"].contains(name) && stamp.type == S_IFDIR) else {
                    throw ConversionError(tr("Zusätzlicher Inhalt im Titelordner: %@", name))
                }
                let key = prefix + "/" + name
                contents[key] = stamp
                if stamp.type == S_IFDIR { pending.append((item, key)) }
            }
        }
        return contents
    }
}
