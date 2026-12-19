import Foundation

/// Only local paths, the chosen settings and the results are persisted.
/// Neither deletion permission nor a running task survives a restart.
struct QueueDocument: Codable, Sendable {
    var directory: URL?
    var discs: [ConversionStore.Entry] = []
    var filter = ConversionStore.FolderFilter.both
    var verify = true
    var folders: Set<URL> = []
    var plans: [WUAPlan] = []
    var roots: [URL] = []
    var excluded: Set<String> = []
    var notes: [String] = []
    var archives: [RestoreStore.Entry] = []
    var outputs: [String: URL] = [:]
    var failures: [String: String] = [:]
    var protectedRoots: Set<URL> = []
    var shares: [String: String] = [:]
    var issues: [BatchIssue] = []

    var count: Int { discs.count + plans.count + archives.count }

    mutating func recover(_ receipt: Receipt?) {
        for i in discs.indices where discs[i].state == .running { discs[i].state = .waiting }
        guard let receipt else { return }
        if let i = discs.firstIndex(where: { $0.id.uuidString == receipt.key }) {
            discs[i].destination = receipt.output
            discs[i].state = .finished(bytes: receipt.bytes, verified: receipt.verified)
        } else if plans.contains(where: { $0.id == receipt.key }) ||
                    archives.contains(where: { $0.source.absoluteString == receipt.key }) {
            outputs[receipt.key] = receipt.output
            failures[receipt.key] = nil
        }
    }
}

struct Receipt: Codable, Sendable {
    let key: String
    let output: URL
    let bytes: Int
    let verified: Bool
}

// All file access is serialized. The small receipt bridges the gap between
// exclusive publication and completing a potentially lengthy source cleanup.
final class QueueStorage: Sendable {
    private let io = DispatchQueue(label: "WudCompress.checkpoint", qos: .utility)
    private let url: URL
    private var receipt: URL { url.appendingPathExtension("published") }
    init(_ url: URL) { self.url = url }

    func load() throws -> QueueDocument? {
        try io.sync {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            var value = try JSONDecoder().decode(QueueDocument.self, from: Data(contentsOf: url))
            value.recover(nil)
            for record in try receipts() { value.recover(record) }
            return value
        }
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }

    private func receipts() throws -> [Receipt] {
        guard FileManager.default.fileExists(atPath: receipt.path) else { return [] }
        return try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: receipt))
    }

    // Only the small result list changes for ordinary completions. A full
    // checkpoint folds in these records every 64 jobs, on edits and at exit.
    func published(_ result: Receipt) throws {
        try io.sync {
            var records = try receipts()
            records.append(result)
            try write(records, to: receipt)
        }
    }

    func save(_ value: QueueDocument, clearReceipt: Bool,
              onError: @escaping @Sendable (String) -> Void) {
        io.async { [self] in
            do {
                if value.count == 0 && value.issues.isEmpty {
                    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                } else {
                    try write(value, to: url)
                }
                if clearReceipt && FileManager.default.fileExists(atPath: receipt.path) {
                    try FileManager.default.removeItem(at: receipt)
                }
            } catch { onError(error.localizedDescription) }
        }
    }

    func flush() { io.sync {} }
}
