import AppKit
import Observation
import UniformTypeIdentifiers

@Observable @MainActor
final class RestoreStore {
    let cleanup = SourceCleanup()
    let batch = Batch()
    struct Entry: Identifiable, Codable, Sendable {
        let source: URL
        let root: URL?
        let titles: [String]
        var detail: String {
            titles.map { title in
                let parts = title.split(separator: " ", maxSplits: 1)
                guard parts.count == 2 else { return title }
                return tr(String(parts[0])) + " " + parts[1]
            }.joined(separator: "   ·   ")
        }
        enum CodingKeys: String, CodingKey { case source, root, titles }
        var icon: Data? = nil
        var id: URL { source }

        static func scan(_ urls: [URL]) throws -> ([Entry], [String]) {
            let result = ImageDiscovery.scan(urls, extensions: ["wua"])
            var notes = result.issues.map { "\($0.url.lastPathComponent) – \($0.message)" }
            var entries = [Entry]()
            // Limit archive metadata and icon previews to two readers.
            var pending = [FileJob<(titles: [String], icon: Data?)>]()
            defer { for job in pending { _ = try? job.wait() } }
            var upcoming = result.files.makeIterator()
            for file in result.files {
                try Task.checkCancellation()
                while pending.count < 2, let next = upcoming.next() {
                    pending.append(FileJob { try WUAExtractor.preview(next) })
                }
                let root = result.roots.filter { file.pathComponents.starts(with: $0.pathComponents) }
                    .min { $0.pathComponents.count < $1.pathComponents.count }
                do {
                    let preview = try pending.removeFirst().wait()
                    entries.append(Entry(source: file, root: root,
                        titles: preview.titles, icon: preview.icon))
                } catch is CancellationError { throw CancellationError() }
                catch { notes.append("\(file.lastPathComponent) – \(error.localizedDescription)") }
            }
            try Task.checkCancellation()
            return (entries, notes)
        }

        func extract(in destination: URL?, progress: (WUAExtractor.Status) -> Void) throws -> URL {
            let folder = source.deletingLastPathComponent()
            var directory = destination ?? folder
            if let root, let destination {
                try OutputTree(root: root, destination: destination).ensureDirectory(for: folder)
                for part in OutputTree.components(for: folder, root: root, destination: destination) {
                    directory.appendPathComponent(part, isDirectory: true)
                }
            }
            return try WUAExtractor(source: source, directory: directory).run(progress: progress)
        }
    }

    private(set) var entries = [Entry]()
    private(set) var outputs = [URL: URL]()
    private(set) var failures = [URL: String]()
    private(set) var current: URL?
    private(set) var status: WUAExtractor.Status?
    private(set) var scanning = false
    private var stopAfterCurrent = false
    private var aborting = false
    var stopping: Bool { stopAfterCurrent || aborting }
    var directory: URL? {
        didSet {
            if let directory { batch.remember([directory]) }
            if !busy && !entries.isEmpty { save() }
        }
    }
    var error: String?
    @ObservationIgnored var afterStop: (() -> Void)?
    @ObservationIgnored private var scanTask: Task<([Entry], [String]), Error>?
    @ObservationIgnored private var worker: Task<VerifiedJob<URL>, Error>?
    @ObservationIgnored private var operation = UUID()

    var busy: Bool { scanning || current != nil }
    var pending: [Entry] { entries.filter { outputs[$0.source] == nil } }

    func chooseSources() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        if let type = UTType(filenameExtension: "wua") { panel.allowedContentTypes = [type] }
        panel.prompt = tr("Einlesen")
        if panel.runModal() == .OK { scan(panel.urls) }
    }

    func chooseDestination() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = tr("Auswählen")
        panel.directoryURL = directory ?? entries.first?.source.deletingLastPathComponent()
        if panel.runModal() == .OK { directory = panel.url }
    }

    func reset() {
        guard !busy else { return }
        cleanup.reset()
        entries = []
        outputs = [:]
        failures = [:]
        batch.reset()
        save()
    }

    func remove(_ id: URL) {
        guard !busy else { return }
        entries.removeAll { $0.id == id }
        if entries.isEmpty { cleanup.reset() }
        outputs[id] = nil
        failures[id] = nil
        if entries.isEmpty { batch.reset() }
        save()
    }

    func scan(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        cleanup.added(urls)
        scanning = true
        let task = Task.detached(priority: .userInitiated) { try Entry.scan(urls) }
        scanTask = task
        Task {
            defer { scanning = false; scanTask = nil; finish() }
            do {
                let (list, notes) = try await task.value
                guard !stopping else { return }
                var seen = Set(entries.map(\.source))
                entries += list.filter { seen.insert($0.source).inserted }
                batch.remember(urls)
                for note in notes { batch.log(tr("Einlesen"), note) }
                save()
                if !notes.isEmpty { error = notes.prefix(12).joined(separator: "\n") }
                else if list.isEmpty { error = tr("Keine WUA-Dateien gefunden.") }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                batch.log(urls.map(\.path).joined(separator: "\n"), error.localizedDescription)
                save()
            }
        }
    }

    func attach(_ url: URL) {
        guard let state = batch.attach(url, cleanup: cleanup) else { return }
        directory = state.directory
        entries = state.archives
        for entry in entries {
            outputs[entry.source] = state.outputs[entry.source.absoluteString]
            failures[entry.source] = state.failures[entry.source.absoluteString]
        }
    }

    private func save() {
        batch.save(QueueDocument(directory: directory, archives: entries,
            outputs: Dictionary(uniqueKeysWithValues: outputs.map { ($0.key.absoluteString, $0.value) }),
            failures: Dictionary(uniqueKeysWithValues: failures.map { ($0.key.absoluteString, $0.value) })), cleanup: cleanup)
    }

    func start(onlyFailed: Bool = false) {
        guard !busy, !pending.isEmpty else { return }
        let queue = pending.filter { !onlyFailed || failures[$0.source] != nil }
        guard !queue.isEmpty else { return }
        guard let action = cleanup.begin(sources: queue.map(\.source)) else { return }
        let destination = directory
        batch.begin(queue.count, locations: queue.map(\.source) + [destination].compactMap { $0 })
        save()
        current = queue[0].id
        Task {
            defer { worker = nil; current = nil; status = nil; batch.end(); save(); finish() }
            var jobs = queue
            var position = 0
            while position < jobs.count {
                if aborting { break }
                let entry = jobs[position]
                let finalPass = position >= queue.count
                position += 1
                let id = UUID()
                operation = id
                current = entry.id
                failures[entry.id] = nil
                status = nil
                let context = batch.job(key: entry.source.absoluteString, source: entry.source, cleanup: cleanup, finalPass: finalPass) { [self] in
                    self.status = nil
                }
                let cleanupProgress = cleanup.reporter()
                defer { cleanup.finishProgress() }
                let task = Task.detached(priority: .userInitiated) { [self] in
                    try await context.run {
                        return try await SourceCleanupJob.runWithRetry(
                            .file(entry.source), destination: destination ?? entry.source.deletingLastPathComponent(),
                            action: finalPass ? .keep : action, retry: context.retry, progress: cleanupProgress,
                            waiting: context.waiting, published: { _, output in try context.published(output) }
                        ) {
                            let folder = try entry.extract(in: destination) { value in
                                Task { @MainActor in
                                    if self.current != nil && self.operation == id && self.cleanup.retry == nil {
                                        self.status = value
                                        self.batch.update(fraction: value.fraction, bytes: value.bytes, phase: value.phase)
                                    }
                                }
                            }
                            return (folder, folder)
                        }
                    }
                }
                worker = task
                do {
                    let result = try await task.value
                    cleanup.record(result.report)
                    for warning in result.report.warnings { batch.log(entry.source.path, warning) }
                    outputs[entry.id] = result.value
                } catch is CancellationError { break }
                catch {
                    failures[entry.id] = error.localizedDescription
                    batch.failure(entry.source, error)
                    if !stopping && !finalPass && context.retry.eligibleForFinalPass(error) {
                        jobs.append(entry)
                        batch.finalPass(entry.source)
                    }
                }
                batch.completed()
                if failures[entry.id] != nil || batch.done.isMultiple(of: 64) || !cleanup.warnings.isEmpty { save() }
                if stopping { break }
            }
        }
    }

    // The first item is already current when start() returns, even if its
    // detached task has not been scheduled yet.
    func cancel(immediately: Bool = false) {
        guard busy else { return }
        batch.requestStop()
        if immediately || scanning {
            aborting = true
            scanTask?.cancel()
            worker?.cancel()
        } else {
            stopAfterCurrent = true
        }
    }

    private func finish() {
        stopAfterCurrent = false
        aborting = false
        afterStop?()
        afterStop = nil
    }
}
