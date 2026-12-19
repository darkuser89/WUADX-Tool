import Foundation

// Only the coordinator waits. Submitted file operations drain normally and
// the main actor never blocks on a suspended conversion.
final class WorkControl: @unchecked Sendable {
    @TaskLocal static var current: WorkControl?
    private let condition = NSCondition()
    private var suspended = false
    private var ending = false

    func pause(_ value: Bool) {
        condition.lock()
        suspended = value && !ending
        condition.broadcast()
        condition.unlock()
    }

    func stopAfterCurrent() {
        condition.lock()
        ending = true
        suspended = false
        condition.broadcast()
        condition.unlock()
    }

    var stopping: Bool {
        condition.lock()
        defer { condition.unlock() }
        return ending
    }

    static func checkpoint(onResume: () throws -> Void = {}) throws {
        try Task.checkCancellation()
        guard let control = current else { return }
        control.condition.lock()
        let waited = control.suspended
        while control.suspended && !Task.isCancelled {
            control.condition.wait(until: Date(timeIntervalSinceNow: 0.25))
        }
        control.condition.unlock()
        try Task.checkCancellation()
        if waited { try onResume() }
    }
}

// One window per pipeline. Compare consecutive groups of small operations,
// probe for more throughput, back off on a sustained latency increase.
struct AdaptiveWindow {
    private(set) var limit = 2
    private var start: TimeInterval
    private var previous: Double?
    private var samples = 0
    private var stable = 0
    private let maximum: Int

    init(maximum: Int = 6, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.maximum = maximum
        start = now
    }

    mutating func completed(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        samples += 1
        guard samples >= 16 else { return }
        let latency = max(0.000001, now - start) / Double(samples)
        if let previous, latency > previous * 1.35 {
            limit = max(1, limit - 1)
            stable = 0
        } else if previous == nil || latency < (previous ?? latency) * 0.93 || stable >= 2 {
            limit = min(maximum, limit + 1)
            stable = 0
        } else {
            stable += 1
        }
        previous = latency
        start = now
        samples = 0
    }
}

/// Keep reads sector-aligned. Limit slow transfers to shorter intervals so a
/// pause can take effect promptly even on a congested share.
struct TransferSizer {
    let network: Bool
    private(set) var size = 2 * 1024 * 1024
    var capacity: Int { network ? 4 * 1024 * 1024 : size }
    mutating func observe(seconds: Double) {
        guard network else { return }
        if seconds > 0.35 { size = max(512 * 1024, size / 2) }
        else if seconds < 0.075 { size = min(capacity, size * 2) }
    }
}
