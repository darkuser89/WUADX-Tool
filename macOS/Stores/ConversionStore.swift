import AppKit
import Observation
import UniformTypeIdentifiers

@Observable @MainActor
final class ConversionStore {
    let cleanup = SourceCleanup()
    enum FolderFilter: String, CaseIterable {
        case both = "Beide"
        case wud = "Nur WUD"
        case wux = "Nur WUX"

        func accepts(_ file: URL) -> Bool {
            switch self {
            case .both: true
            case .wud: file.pathExtension.lowercased() == "wud"
            case .wux: file.pathExtension.lowercased() == "wux"
            }
        }
    }

    struct Entry: Identifiable, Sendable {
        enum State: Equatable, Sendable {
            case inspecting, waiting, running
            case finished(bytes: Int, verified: Bool)
            case failed(String)
        }

        let id = UUID()
        let source: URL
        var fromFolder = false
        var root: URL?
        var destinationLabel: String?
        var info: ImageInfo?
        var destination: URL?
        var state = State.inspecting

        var output: URL? {
            if case .finished = state { return destination }
            return nil
        }
        var failed: Bool {
            if case .failed = state { return true }
            return false
        }
    }

    // Keep a stable order and completed states when toggling the folder filter.
    private var items: [Entry] = []
    private(set) var folderFilter: FolderFilter = .both
    var entries: [Entry] { folderFilter == .both ? items : items.filter { included($0) } }
    var hiddenCount: Int { items.count - entries.count }

    private func included(_ entry: Entry) -> Bool {
        !entry.fromFolder || folderFilter.accepts(entry.source)
    }

    func setFolderFilter(_ filter: FolderFilter) {
        guard !busy, filter != folderFilter else { return }
        cleanup.mode = .keep
        folderFilter = filter
        setDirectory(directory)
        beginInspection()
    }

    private(set) var directory: URL?
    private(set) var scanning = false
    @ObservationIgnored private var pendingInputs: [URL] = []
    @ObservationIgnored private var scanTask: Task<ImageDiscovery, Never>?
    @ObservationIgnored private var scanID = UUID()
    @ObservationIgnored private var reserved = Set<String>()
    @ObservationIgnored private var discoveredFolders = Set<URL>()
    @ObservationIgnored private var preparedRoots = Set<URL>()
    private(set) var busy = false
    private(set) var stopping = false
    private(set) var update: Update?
    @ObservationIgnored private var cleanupAction: CleanupAction = .keep
    @ObservationIgnored private var cleanupIDs = Set<UUID>()
    var verify = true {
        didSet { if !verify { cleanup.mode = .keep } }
    }
    var error: String?
    @ObservationIgnored var afterStop: (() -> Void)?
    @ObservationIgnored private var worker: Task<VerifiedJob<Int>, Error>?
    @ObservationIgnored private var inspecting = false
    @ObservationIgnored private var runID = UUID()

    var activeIndex: Int? { entries.firstIndex { $0.state == .running } }
    var waitingCount: Int { entries.filter { $0.state == .waiting }.count }
    var preparing: Bool { scanning || entries.contains { $0.state == .inspecting } }
    var outputs: [URL] { entries.compactMap(\.output) }
    var failedCount: Int { entries.filter { $0.failed }.count }

    func chooseFiles() {
        guard !stopping else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder] + ["wud", "wux"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.prompt = tr("Hinzufügen")
        if panel.runModal() == .OK { enqueue(panel.urls) }
    }

    func chooseFolder() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = directory ?? entries.first?.source.deletingLastPathComponent()
        panel.prompt = tr("Auswählen")
        if panel.runModal() == .OK, let url = panel.url { setDirectory(url) }
    }

    func setDirectory(_ folder: URL?) {
        guard !busy else { return }
        directory = folder?.resolvingSymlinksInPath()
        for index in items.indices where items[index].state == .waiting {
            items[index].destination = nil
            items[index].destinationLabel = nil
        }
        reserved = Set(items.compactMap { $0.destination?.standardizedFileURL.path.lowercased() })
        for index in items.indices where items[index].state == .waiting && included(items[index]) {
            assignDestination(at: index)
        }
    }

    func enqueue(_ urls: [URL]) {
        guard !stopping, !urls.isEmpty else { return }
        if !busy && !scanning && !items.isEmpty && items.allSatisfy({ $0.output != nil }) { clear() }
        if !busy { cleanup.added(urls) }
        pendingInputs += urls
        if !scanning { scanNext() }
    }

    private func scanNext() {
        let inputs = pendingInputs
        pendingInputs.removeAll()
        scanning = true
        let id = UUID()
        scanID = id
        let task = Task.detached(priority: .userInitiated) { ImageDiscovery.scan(inputs) }
        scanTask = task
        Task {
            let result = await task.value
            guard scanID == id else { return }
            scanTask = nil
            append(result)
            if pendingInputs.isEmpty {
                scanning = false
                advance()
            } else {
                scanNext()
            }
        }
    }

    func stopSearch() {
        scanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        pendingInputs.removeAll()
        scanning = false
        advance()
    }

    private func append(_ result: ImageDiscovery) {
        if result.files.isEmpty && result.issues.isEmpty {
            error = tr("Keine WUD- oder WUX-Dateien in der Auswahl gefunden.")
            return
        }
        // When selections overlap, the outermost selected folder defines the path.
        let roots = result.roots.sorted { $0.pathComponents.count < $1.pathComponents.count }
        func rootFor(_ url: URL) -> URL? {
            roots.first { url.pathComponents.starts(with: $0.pathComponents) }
        }
        discoveredFolders.formUnion(result.folders)
        preparedRoots.subtract(roots)
        for index in items.indices where items[index].state == .waiting || items[index].state == .inspecting {
            guard let root = rootFor(items[index].source),
                  root.pathComponents.count < (items[index].root?.pathComponents.count ?? Int.max) else { continue }
            items[index].root = root
            if let old = items[index].destination {
                reserved.remove(old.standardizedFileURL.path.lowercased())
                assignDestination(at: index)
            }
        }
        // A later explicit drop can also promote a previously filtered file.
        for index in items.indices where items[index].fromFolder &&
            result.directPaths.contains(items[index].source.standardizedFileURL.path) {
            items[index].fromFolder = false
            if items[index].state == .waiting && items[index].destination == nil {
                assignDestination(at: index)
            }
        }
        var known = Set(items.map { $0.source.standardizedFileURL.path })
        // Re-scanning a folder during conversion must not feed its new outputs back into the queue.
        if busy {
            for entry in items where entry.output != nil || entry.state == .running {
                if let target = entry.destination { known.insert(target.standardizedFileURL.path) }
            }
        }
        for url in result.files where known.insert(url.standardizedFileURL.path).inserted {
            let direct = result.directPaths.contains(url.standardizedFileURL.path)
            items.append(Entry(source: url, fromFolder: !direct, root: rootFor(url)))
        }
        for issue in result.issues where known.insert(issue.url.standardizedFileURL.path).inserted {
            var entry = Entry(source: issue.url)
            entry.state = .failed(issue.message)
            items.append(entry)
        }
        beginInspection()
    }

    private func beginInspection() {
        guard !inspecting else { return }
        inspecting = true
        Task { await inspectFiles() }
    }

    // One inspector keeps the ordering deterministic across several drops.
    private func inspectFiles() async {
        defer { inspecting = false }
        while let entry = items.first(where: { $0.state == .inspecting && included($0) }) {
            let result = await Task.detached {
                Result { try DiscImage(entry.source).info }
            }.value
            guard let index = items.firstIndex(where: { $0.id == entry.id }), included(items[index]) else { continue }
            switch result {
            case .success(let info):
                items[index].info = info
                items[index].state = .waiting
                assignDestination(at: index)
            case .failure(let issue):
                items[index].state = .failed(issue.localizedDescription)
            }
            advance()
        }
    }

    private func assignDestination(at index: Int) {
        let entry = items[index]
        guard let info = entry.info else { return }
        let originalFolder = entry.source.deletingLastPathComponent()
        let components = OutputTree.components(for: originalFolder, root: entry.root, destination: directory)
        let folder = components.reduce(directory ?? originalFolder) { $0.appendingPathComponent($1, isDirectory: true) }
        let proposed = info.destination(for: entry.source, in: folder)
        var target = proposed
        var number = 2
        while reserved.contains(target.standardizedFileURL.path.lowercased()) ||
                FileManager.default.fileExists(atPath: target.path) {
            let name = proposed.deletingPathExtension().lastPathComponent
            target = folder.appendingPathComponent("\(name) \(number)").appendingPathExtension(info.outputExtension)
            number += 1
        }
        reserved.insert(target.standardizedFileURL.path.lowercased())
        items[index].destination = target
        items[index].destinationLabel = (components + [target.lastPathComponent]).joined(separator: "/")
    }

    func remove(_ id: UUID) {
        guard !busy else { return }
        items.removeAll { $0.id == id }
        reserved = Set(items.compactMap { $0.destination?.standardizedFileURL.path.lowercased() })
        if items.isEmpty && !scanning { clear() }
    }

    func clear() {
        guard !busy else { return }
        stopSearch()
        items.removeAll()
        cleanup.reset()
        reserved.removeAll()
        discoveredFolders.removeAll()
        preparedRoots.removeAll()
        directory = nil
        error = nil
    }

    func start() {
        guard !busy, waitingCount > 0 else { return }
        let queue = entries.filter { $0.state == .waiting }
        guard let action = cleanup.begin(sources: queue.map(\.source), verified: verify) else { return }
        preparedRoots.removeAll()
        cleanupAction = action
        cleanupIDs = Set(queue.map(\.id))
        busy = true
        advance()
    }

    // Only the completion of the current worker can release the next job.
    private func advance() {
        guard busy, worker == nil else { return }
        if !stopping, let index = items.firstIndex(where: { included($0) && ($0.state == .waiting || $0.state == .inspecting) }) {
            let entry = items[index]
            guard let info = entry.info, let target = entry.destination else { return }
            items[index].state = .running
            let id = UUID()
            runID = id
            let job = Converter(source: entry.source, destination: target, verify: verify)
            let action = job.verify && cleanupIDs.contains(entry.id) ? cleanupAction : .keep
            let destination = directory
            let folders: Set<URL>
            if destination != nil, let root = entry.root, preparedRoots.insert(root).inserted {
                folders = discoveredFolders
            } else {
                folders = []
            }
            let task = Task.detached(priority: .userInitiated) { [self] in
                if let destination, let root = entry.root {
                    let tree = OutputTree(root: root, destination: destination)
                    if !folders.isEmpty {
                        let failures = try tree.recreate(folders)
                        if failures > 0 {
                            await MainActor.run {
                                self.error = tr("Einige Unterordner konnten nicht angelegt werden (%@). Die übrigen Dateien werden weiter verarbeitet.", failures)
                            }
                        }
                    }
                    try tree.ensureDirectory(for: entry.source.deletingLastPathComponent())
                }
                return try SourceCleanupJob.run(.file(entry.source), action: action) {
                    let bytes = try job.run(expected: info) { progress in
                        Task { @MainActor in
                            if self.runID == id && self.worker != nil { self.update = progress }
                        }
                    }
                    return (bytes, target)
                }
            }
            worker = task
            Task {
                // Rows may only be appended while the queue runs, so index stays valid.
                do {
                    let result = try await task.value
                    cleanup.record(result.report)
                    items[index].state = .finished(bytes: result.value, verified: job.verify)
                } catch is CancellationError {
                    items[index].state = .waiting
                } catch {
                    items[index].state = .failed(error.localizedDescription)
                }
                worker = nil
                update = nil
                advance()
            }
            return
        }
        if scanning && !stopping { return }
        cleanupAction = .keep
        cleanupIDs.removeAll()
        busy = false
        stopping = false
        afterStop?()
        afterStop = nil
    }

    func cancel() {
        guard busy else { return }
        stopping = true
        worker?.cancel()
        stopSearch()
    }
}
