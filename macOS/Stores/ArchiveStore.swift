import AppKit
import Observation

@Observable @MainActor
final class ArchiveStore {
    let cleanup = SourceCleanup()
    let batch = Batch()
    enum Mode { case disc, pack, restore }
    var mode = Mode.disc
    private(set) var plans = [WUAPlan]()
    private(set) var notes = [String]()
    private(set) var directory: URL?
    private(set) var scanning = false
    private(set) var current: String?
    private(set) var status: WUAEncoder.Status?
    private var stopAfterCurrent = false
    private var aborting = false
    var stopping: Bool { stopAfterCurrent || aborting }
    private(set) var outputs = [String: URL]()
    private(set) var failures = [String: String]()
    var excluded = Set<String>() { didSet { if !busy { save() } } }
    var error: String?
    @ObservationIgnored var afterStop: (() -> Void)?
    @ObservationIgnored private var roots = [URL]()
    @ObservationIgnored private var scanTask: Task<WUACatalog, Error>?
    @ObservationIgnored private var worker: Task<VerifiedJob<URL>, Error>?
    @ObservationIgnored private var operation = UUID()

    var busy: Bool { scanning || current != nil }
    var pending: [WUAPlan] { plans.filter { !excluded.contains($0.id) && outputs[$0.id] == nil } }

    init(directory: URL? = nil) { self.directory = directory }

    func chooseSources() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = tr("Einlesen")
        if panel.runModal() == .OK { scan(panel.urls) }
    }

    func chooseDestination() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = tr("Auswählen")
        panel.directoryURL = directory ?? plans.first?.game.folder.deletingLastPathComponent()
        if panel.runModal() == .OK { directory = panel.url; batch.remember([directory].compactMap { $0 }); save() }
    }

    func reset() {
        guard !busy else { return }
        cleanup.reset()
        batch.reset()
        plans = []
        roots = []
        notes = []
        outputs = [:]
        failures = [:]
        excluded = []
        error = nil
    }

    func scan(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        cleanup.mode = .keep
        let folders = roots + urls
        scanning = true
        let task = Task.detached(priority: .userInitiated) { try WUACatalog.discover(folders) }
        scanTask = task
        Task {
            defer { scanning = false; scanTask = nil; finish() }
            do {
                let catalog = try await task.value
                guard !stopping else { return }
                let grouped = catalog.grouped()
                guard !catalog.titles.isEmpty || !grouped.notes.isEmpty else {
                    error = tr("Keine entpackten Wii-U-Titel mit code, content und meta gefunden.")
                    return
                }
                cleanup.reset()
                cleanup.added(folders)
                roots = folders
                let previous = Dictionary(plans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                plans = grouped.plans
                notes = grouped.notes
                let same = Set(plans.filter { previous[$0.id] == $0 }.map(\.id))
                failures = failures.filter { same.contains($0.key) }
                outputs = outputs.filter { same.contains($0.key) }
                excluded.formIntersection(same)
                batch.remember(folders)
                for note in notes { batch.log(tr("Einlesen"), note) }
                save()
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
        plans = state.plans
        roots = state.roots
        notes = state.notes
        outputs = state.outputs
        failures = state.failures
        excluded = state.excluded
    }

    private func save() {
        batch.save(QueueDocument(directory: directory, plans: plans, roots: roots,
                                 excluded: excluded, notes: notes, outputs: outputs, failures: failures), cleanup: cleanup)
    }

    func start(onlyFailed: Bool = false) {
        guard !busy, !pending.isEmpty else { return }
        if directory == nil { chooseDestination() }
        guard let directory else { return }
        let queue = pending.filter { !onlyFailed || failures[$0.id] != nil }
        guard !queue.isEmpty else { return }
        guard let action = cleanup.begin(sources: queue.flatMap { $0.titles.map(\.folder) }) else { return }
        batch.begin(queue.count, locations: queue.flatMap { $0.titles.map(\.folder) } + [directory])
        save()
        current = queue[0].id
        Task {
            defer { worker = nil; current = nil; status = nil; batch.end(); save(); finish() }
            var jobs = queue
            var position = 0
            while position < jobs.count {
                if aborting { break }
                let plan = jobs[position]
                let finalPass = position >= queue.count
                position += 1
                let id = UUID()
                operation = id
                current = plan.id
                status = nil
                failures[plan.id] = nil
                let context = batch.job(key: plan.id, source: plan.game.folder, cleanup: cleanup, finalPass: finalPass) { [self] in
                    self.status = nil
                }
                let cleanupProgress = cleanup.reporter()
                defer { cleanup.finishProgress() }
                let task = Task.detached(priority: .userInitiated) { [self] in
                    try await context.run {
                        let target = plan.output(in: directory)
                        let encoder = WUAEncoder(plan: plan, destination: target)
                        return try await SourceCleanupJob.runWithRetry(
                            .titles(plan.titles.map(\.folder)), destination: target,
                            action: finalPass ? .keep : action, retry: context.retry, progress: cleanupProgress,
                            waiting: context.waiting, published: { _, output in try context.published(output) }
                        ) {
                            _ = try encoder.run { value in
                                Task { @MainActor in
                                    if self.current != nil && self.operation == id && self.cleanup.retry == nil {
                                        self.status = value
                                        self.batch.update(fraction: (value.checking ? 0.5 : 0) + 0.5 * value.fraction, bytes: value.bytes, phase: value.phase)
                                    }
                                }
                            }
                            return (target, target)
                        }
                    }
                }
                worker = task
                do {
                    let result = try await task.value
                    cleanup.record(result.report)
                    for warning in result.report.warnings { batch.log(plan.game.folder.path, warning) }
                    outputs[plan.id] = result.value
                } catch is CancellationError {
                    break
                } catch {
                    failures[plan.id] = error.localizedDescription
                    batch.failure(plan.game.folder, error)
                    if !stopping && !finalPass && context.retry.eligibleForFinalPass(error) {
                        jobs.append(plan)
                        batch.finalPass(plan.game.folder)
                    }
                }
                batch.completed()
                if failures[plan.id] != nil || batch.done.isMultiple(of: 64) || !cleanup.warnings.isEmpty { save() }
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
