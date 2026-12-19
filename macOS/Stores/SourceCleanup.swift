import AppKit
import Observation
import Darwin

/// A one-run choice, separate for each mode. A cleanup warning must never make
/// a verified output look like a failed conversion or trigger another run.
@Observable @MainActor
final class SourceCleanup {
    enum Mode { case keep, trash, delete }
    var mode: Mode = .keep
    var retry: NASRetry.Wait?
    private(set) var progress: CleanupProgress?
    @ObservationIgnored private var progressID: UUID?

    // Each queued game has its own token. Late callbacks must never overwrite
    // the next game's progress or return from deletion to checking.
    func reporter() -> @Sendable (CleanupProgress) -> Void {
        let id = UUID()
        progressID = id
        progress = nil
        return { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.progressID == id else { return }
                if let old = self.progress {
                    guard value.phase.rawValue > old.phase.rawValue ||
                            (value.phase == old.phase && value.completed > old.completed) else { return }
                }
                self.progress = value
            }
        }
    }

    func finishProgress() {
        retry = nil
        progressID = nil
        progress = nil
    }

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
    @ObservationIgnored var protectedRoots = Set<URL>()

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
        // Cancelling leaves the picker unchanged. Approval is valid only
        // for the paths shown in this invocation, never for a later start.
        let selection = mode
        if verified, selection == .delete {
            guard confirmDeletion(sources) else { return nil }
        }
        mode = .keep
        guard verified, selection != .keep else { return .keep }
        let roots = protectedRoots.map { $0.standardizedFileURL.pathComponents }
        let allowed = Set(sources.filter { url in
            !roots.contains { url.standardizedFileURL.pathComponents.starts(with: $0) }
        })
        if selection == .delete { return .delete(allowed) }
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
        finishProgress()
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

struct CleanupProgress: Sendable {
    enum Phase: Int, Sendable { case checking, deleting, trash }
    let phase: Phase
    let completed: Int
    let total: Int
    var fraction: Double { Double(completed) / Double(max(1, total)) }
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

    private struct Baseline {
        let urls: [URL]
        let folders: Bool
        let before: Result<[[String: Stamp]], Error>?
    }

    private static func prepare(_ sources: Sources, action: CleanupAction) throws -> Baseline {
        try Task.checkCancellation()
        let urls: [URL]
        let folders: Bool
        switch sources {
        case .file(let url): urls = [url]; folders = false
        case .titles(let titles): urls = titles; folders = true
        }
        if case .keep = action { return Baseline(urls: urls, folders: folders, before: nil) }
        let before = Result { try urls.map { try snapshot($0, folder: folders) } }
        try Task.checkCancellation()
        return Baseline(urls: urls, folders: folders, before: before)
    }

    // Keep the original snapshot across attempts. A source changed while
    // offline must not become eligible for deletion by taking a new snapshot.
    static func runWithRetry<Value: Sendable>(_ sources: Sources, destination: URL,
                                             action: CleanupAction, retry: NASRetry = NASRetry(),
                                             progress: (CleanupProgress) -> Void = { _ in },
                                             waiting: NASRetry.Waiting,
                                             published: (Value, URL) throws -> Void = { _, _ in },
                                             operation: () throws -> (Value, URL)) async throws -> VerifiedJob<Value> {
        let baseline = try prepare(sources, action: action)
        let result = try await retry.run(locations: baseline.urls + [destination],
                                         waiting: waiting, operation: operation)
        do { try published(result.0, result.1) }
        catch {
            // The archive is valid. Losing its local receipt must never cause
            // another conversion or authorize deleting its sources.
            return VerifiedJob(value: result.0, report: CleanupReport(warnings: [error.localizedDescription]))
        }
        return finish(result, baseline: baseline, action: action, isRemote: DiskFile.isRemote, progress: progress)
    }

    static func run<Value: Sendable>(_ sources: Sources, action: CleanupAction,
                                     isRemote: (URL) -> Bool = DiskFile.isRemote,
                                     progress: (CleanupProgress) -> Void = { _ in },
                                     operation: () throws -> (Value, URL)) throws -> VerifiedJob<Value> {
        let baseline = try prepare(sources, action: action)
        return finish(try operation(), baseline: baseline, action: action, isRemote: isRemote, progress: progress)
    }

    private static func finish<Value: Sendable>(_ result: (Value, URL), baseline: Baseline, action: CleanupAction,
                                                isRemote: (URL) -> Bool, progress: (CleanupProgress) -> Void) -> VerifiedJob<Value> {
        let (value, output) = result
        guard let before = baseline.before else { return VerifiedJob(value: value, report: CleanupReport()) }
        let urls = baseline.urls
        let folders = baseline.folders
        var report = CleanupReport()
        do {
            try Task.checkCancellation()
            let originals = try before.get()
            var total = originals.reduce(0) { $0 + $1.count }
            var phase = CleanupProgress.Phase.checking
            var completed = 0
            var lastUpdate = ContinuousClock.now
            func publish() {
                progress(CleanupProgress(phase: phase, completed: completed, total: total))
                lastUpdate = .now
            }
            func advance() {
                guard completed < total else { return }
                completed += 1
                if completed == 1 || completed == total || lastUpdate.duration(to: .now) >= .milliseconds(100) {
                    publish()
                }
            }
            publish()
            let result = try Stamp(output)
            let path = output.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            // Check every member before removing any part of a game.
            for (url, saved) in zip(urls, originals) {
                if case .delete(let allowed) = action, !allowed.contains(url) {
                    throw ConversionError(tr("Link oder nicht unterstützter Dateityp."))
                }
                guard !path.starts(with: url.resolvingSymlinksInPath().standardizedFileURL.pathComponents),
                      saved == (try snapshot(url, folder: folders, visited: advance)) else {
                    throw ConversionError(tr("Quelle geändert oder Ausgabe im Quellordner."))
                }
            }
            try Task.checkCancellation()
            completed = 0
            if case .trash = action {
                phase = .trash
                total = urls.count
            } else {
                phase = .deleting
            }
            publish()
            for (url, saved) in zip(urls, originals) {
                try WorkControl.checkpoint()
                guard try Stamp(output) == result, try Stamp(url) == saved[""] else {
                    throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
                }
                switch action {
                case .keep: break
                case .trash(let trash):
                    try Task.checkCancellation()
                    try trash(url)
                    report.moved += 1
                    advance()
                case .delete:
                    try deleteOriginal(url, snapshot: saved, parallel: folders && isRemote(url), finished: advance) {
                        guard try Stamp(output) == result else {
                            throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
                        }
                    }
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

    private struct Stamp: Equatable, Sendable {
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

    private static func check(_ name: String, from directory: Int32, at item: URL, saved: Stamp) throws {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw DiskFile.failure(item, errno)
        }
        guard try Stamp(info) == saved else {
            throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
        }
    }

    private static func removeFile(_ name: String, from directory: Int32, at item: URL, saved: Stamp) throws {
        try check(name, from: directory, at: item, saved: saved)
        try Task.checkCancellation()
        guard unlinkat(directory, name, 0) == 0 else { throw DiskFile.failure(item, errno) }
    }

    // Only sibling files overlap on network volumes. Wait for every submitted
    // unlink before closing the pinned descriptor, including on error or stop.
    private static func deleteOriginal(_ url: URL, snapshot: [String: Stamp], parallel: Bool,
                                       finished: () -> Void, revalidate: () throws -> Void) throws {
        let parent = url.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw DiskFile.failure(parent, errno) }
        defer { close(fd) }
        let children = Dictionary(grouping: snapshot.keys.filter { !$0.isEmpty }) { key in
            String(key.prefix(upTo: key.lastIndex(of: "/")!))
        }
        var window = AdaptiveWindow(maximum: 4)
        func remove(_ path: String, from directory: Int32, at item: URL) throws {
            try Task.checkCancellation()
            guard let saved = snapshot[path] else {
                throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
            }
            let name = item.lastPathComponent
            if saved.type == S_IFREG {
                try removeFile(name, from: directory, at: item, saved: saved)
                finished()
                return
            }
            try check(name, from: directory, at: item, saved: saved)
            let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw DiskFile.failure(item, errno) }
            defer { close(child) }
            var info = stat()
            guard fstat(child, &info) == 0, try Stamp(info) == saved else {
                throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
            }
            var pending = [FileJob<Void>]()
            func collect() throws {
                try pending.removeFirst().wait()
                window.completed()
                finished()
            }
            defer { while !pending.isEmpty { try? collect() } }
            for key in children[path] ?? [] {
                try WorkControl.checkpoint(onResume: revalidate)
                guard let entry = snapshot[key] else {
                    throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
                }
                let filename = String(key.dropFirst(path.count + 1))
                let folder = entry.type == S_IFDIR
                // Supplying the type avoids an implicit network metadata query.
                let childURL = item.appendingPathComponent(filename, isDirectory: folder)
                if parallel && !folder {
                    while pending.count >= window.limit { try collect() }
                    try Task.checkCancellation()
                    pending.append(FileJob {
                        try removeFile(filename, from: child, at: childURL, saved: entry)
                    })
                } else {
                    while !pending.isEmpty { try collect() }
                    try remove(key, from: child, at: childURL)
                }
            }
            while !pending.isEmpty { try collect() }
            try Task.checkCancellation()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_dev == saved.device, info.st_ino == saved.inode else {
                throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
            }
            try Task.checkCancellation()
            guard unlinkat(directory, name, AT_REMOVEDIR) == 0 else { throw DiskFile.failure(item, errno) }
            finished()
        }
        try remove("", from: fd, at: url)
    }

    private static func snapshot(_ url: URL, folder: Bool, visited: () -> Void = {}) throws -> [String: Stamp] {
        try WorkControl.checkpoint()
        let root = try Stamp(url)
        guard root.type == (folder ? S_IFDIR : S_IFREG) else {
            throw ConversionError(tr("Quelle oder Ausgabe wurde geändert."))
        }
        visited()
        var contents = ["": root]
        guard folder else { return contents }
        var pending: [(URL, String)] = [(url, "")]
        while let (directory, prefix) = pending.popLast() {
            try WorkControl.checkpoint()
            for item in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                try WorkControl.checkpoint()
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
                visited()
                if stamp.type == S_IFDIR { pending.append((item, key)) }
            }
        }
        return contents
    }
}
