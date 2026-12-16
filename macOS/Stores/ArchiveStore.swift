import AppKit
import Observation

@Observable @MainActor
final class ArchiveStore {
    let cleanup = SourceCleanup()
    enum Mode { case disc, pack, restore }
    var mode = Mode.disc
    private(set) var plans = [WUAPlan]()
    private(set) var notes = [String]()
    private(set) var directory: URL?
    private(set) var scanning = false
    private(set) var current: String?
    private(set) var status: WUAEncoder.Status?
    private(set) var stopping = false
    private(set) var outputs = [String: URL]()
    private(set) var failures = [String: String]()
    var excluded = Set<String>()
    var error: String?
    @ObservationIgnored var afterStop: (() -> Void)?
    @ObservationIgnored private var roots = [URL]()
    @ObservationIgnored private var scanTask: Task<WUACatalog, Error>?
    @ObservationIgnored private var worker: Task<VerifiedJob<URL>, Error>?
    @ObservationIgnored private var operation = UUID()

    var busy: Bool { scanning || current != nil }
    var pending: [WUAPlan] { plans.filter { !excluded.contains($0.id) && outputs[$0.id] == nil } }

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
        if panel.runModal() == .OK { directory = panel.url }
    }

    func reset() {
        guard !busy else { return }
        cleanup.reset()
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
                plans = grouped.plans
                notes = grouped.notes
                failures = [:]
                outputs = [:]
                excluded = []
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }

    func start() {
        guard !busy, !pending.isEmpty else { return }
        if directory == nil { chooseDestination() }
        guard let directory else { return }
        let queue = pending
        guard let action = cleanup.begin(sources: queue.flatMap { $0.titles.map(\.folder) }) else { return }
        current = queue[0].id
        Task {
            defer { worker = nil; current = nil; status = nil; finish() }
            for plan in queue {
                if stopping { break }
                let id = UUID()
                operation = id
                current = plan.id
                status = nil
                failures[plan.id] = nil
                let task = Task.detached(priority: .userInitiated) { [self] in
                    let target = plan.output(in: directory)
                    let encoder = WUAEncoder(plan: plan, destination: target)
                    return try SourceCleanupJob.run(.titles(plan.titles.map(\.folder)), action: action) {
                        _ = try encoder.run { value in
                            Task { @MainActor in
                                if self.current != nil && self.operation == id { self.status = value }
                            }
                        }
                        return (target, target)
                    }
                }
                worker = task
                do {
                    let result = try await task.value
                    cleanup.record(result.report)
                    outputs[plan.id] = result.value
                } catch is CancellationError {
                    break
                } catch { failures[plan.id] = error.localizedDescription }
            }
        }
    }

    func cancel() {
        guard busy else { return }
        stopping = true
        worker?.cancel()
        scanTask?.cancel()
    }

    private func finish() {
        stopping = false
        afterStop?()
        afterStop = nil
    }
}
