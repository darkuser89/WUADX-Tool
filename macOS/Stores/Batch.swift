import AppKit
import Observation

struct BatchIssue: Codable, Sendable, Identifiable {
    var id = UUID()
    var date = Date()
    let path: String
    let message: String
    var line: String { "\(date.formatted())  \(path)\n\(message)" }
}

struct BatchJob: Sendable {
    let control: WorkControl
    let retry: NASRetry
    let waiting: NASRetry.Waiting
    let storage: QueueStorage?
    let key: String

    func run<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        try await WorkControl.$current.withValue(control) {
            try WorkControl.checkpoint()
            try await retry.monitor?.wait(waiting: waiting)
            return try await operation()
        }
    }

    func published(_ output: URL, bytes: Int = 0, verified: Bool = true) throws {
        try storage?.published(Receipt(key: key, output: output, bytes: bytes, verified: verified))
    }
}

@Observable @MainActor
final class Batch {
    private(set) var running = false
    private(set) var paused = false
    private(set) var offline = false
    private(set) var total = 0
    private(set) var done = 0
    private(set) var partial = 0.0
    private(set) var speed = 0.0
    private(set) var issues: [BatchIssue] = []
    private(set) var storageError: String?
    var restored = false
    var fraction: Double { min(1, (Double(done) + partial) / Double(max(1, total))) }

    @ObservationIgnored private var startTime = 0.0
    @ObservationIgnored private var suspendedAt: Double?
    @ObservationIgnored private var sampling: (String, Int, Double)?
    @ObservationIgnored private var control = WorkControl()
    @ObservationIgnored private var shares = [String: String]()
    @ObservationIgnored private var activeShares = [String: String]()
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var storage: QueueStorage?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var preventingSleep: Bool { activity != nil }

    func attach(_ url: URL, cleanup: SourceCleanup) -> QueueDocument? {
        let file = QueueStorage(url)
        storage = file
        do {
            guard let state = try file.load() else { return nil }
            cleanup.protectedRoots = state.protectedRoots
            cleanup.mode = .keep
            issues = state.issues
            shares = state.shares
            restored = state.count > 0
            return state
        } catch {
            storageError = error.localizedDescription
            return nil
        }
    }

    func save(_ document: @autoclosure () -> QueueDocument, cleanup: SourceCleanup, clearReceipt: Bool = true) {
        guard let storage else { return }
        var state = document()
        state.protectedRoots = cleanup.protectedRoots
        state.issues = issues
        state.shares = shares
        storage.save(state, clearReceipt: clearReceipt) { [weak self] message in
            Task { @MainActor in self?.storageError = message }
        }
    }

    func flush() { storage?.flush() }

    func remember(_ locations: [URL]) {
        shares.merge(ShareMonitor.shares(for: locations)) { old, _ in old }
    }

    func reset() {
        restored = false
        issues = []
        shares = [:]
        storageError = nil
    }

    func begin(_ count: Int, locations: [URL]) {
        remember(locations)
        activeShares = shares.filter { path, _ in
            locations.contains { $0.path == path || $0.path.hasPrefix(path + "/") }
        }
        control = WorkControl()
        total = count
        done = 0
        partial = 0
        speed = 0
        sampling = nil
        restored = false
        running = true
        startTime = now
        updateActivity()
    }

    func add(_ count: Int = 1) { total += count }

    func job(key: String, source: URL, cleanup: SourceCleanup, finalPass: Bool = false,
             resetProgress: @escaping @MainActor @Sendable () -> Void) -> BatchJob {
        partial = 0
        speed = 0
        sampling = nil
        let additional = shares.filter { path, _ in source.path == path || source.path.hasPrefix(path + "/") }
        let monitor = ShareMonitor(required: activeShares.merging(additional) { old, _ in old })
        let waiting: NASRetry.Waiting = { [weak self] wait in
            guard let self else { return }
            cleanup.retry = wait
            self.offline = wait?.offline != nil
            self.updateActivity()
            self.sampling = nil
            self.speed = 0
            self.partial = 0
            if let wait, wait.seconds == wait.delay {
                let reason = wait.offline.map { tr("Warte auf NAS · %@", $0) }
                    ?? tr("NAS-Verbindungsfehler · Neuer Versuch %@ von %@ in %@ s", wait.attempt, wait.limit, wait.seconds)
                self.log(source.path, [reason, wait.detail].compactMap { $0 }.joined(separator: "\n"))
            }
            resetProgress()
        }
        return BatchJob(control: control, retry: NASRetry(monitor: monitor, delays: finalPass ? [] : [5, 15, 30]), waiting: waiting, storage: storage, key: key)
    }

    func update(fraction: Double, bytes: Int, phase: String, at time: Double? = nil) {
        guard running, !paused, !offline else { return }
        partial = min(0.999, max(partial, fraction))
        let t = time ?? now
        guard let (lastPhase, previous, stamp) = sampling, lastPhase == phase, bytes >= previous else {
            sampling = (phase, bytes, t)
            speed = 0
            return
        }
        guard t - stamp >= 0.45 else { return }
        let rate = Double(bytes - previous) / (t - stamp) / 1_000_000
        speed = speed > 0 ? 0.65 * speed + 0.35 * rate : rate
        sampling = (phase, bytes, t)
    }

    var liveRate: Double {
        guard let sampling, now - sampling.2 < 3 else { return 0 }
        return speed
    }

    func remaining() -> TimeInterval? {
        let elapsed = (suspendedAt ?? now) - startTime
        guard elapsed >= 3, fraction > 0.001, fraction < 1 else { return nil }
        return elapsed * (1 - fraction) / fraction
    }

    func finalPass(_ source: URL) {
        add()
        log(source.path, tr("Ein letzter Versuch am Ende der Warteschlange. Originale bleiben erhalten."))
    }

    func completed() {
        done += 1
        partial = 0
        speed = 0
        sampling = nil
    }

    func togglePause() {
        guard running else { return }
        paused.toggle()
        control.pause(paused)
        sampling = nil
        speed = 0
        updateActivity()
    }

    func requestStop() {
        control.stopAfterCurrent()
        paused = false
        updateActivity()
    }

    func end() {
        control.pause(false)
        paused = false
        offline = false
        running = false
        updateActivity()
    }

    private func updateActivity() {
        if paused || offline {
            if suspendedAt == nil { suspendedAt = now }
        } else if let suspendedAt {
            startTime += now - suspendedAt
            self.suspendedAt = nil
        }
        if running && !paused {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                                reason: "WudCompress batch")
            }
        } else if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    func log(_ path: String, _ message: String) {
        issues.append(BatchIssue(path: path, message: message))
    }

    func failure(_ source: URL, _ error: Error) {
        let path = (error as? ConversionError)?.io?.url.path ?? (error as NSError).userInfo[NSFilePathErrorKey] as? String
        let detail = path.map { $0 == source.path ? "" : $0 + "\n" } ?? ""
        log(source.path, detail + error.localizedDescription)
    }

    func export(to url: URL) throws {
        try issues.map(\.line).joined(separator: "\n\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
