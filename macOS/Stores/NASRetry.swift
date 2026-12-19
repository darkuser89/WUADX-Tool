import Darwin
import Foundation

/// Retry one conversion at a time. Never reuse file descriptors after an SMB reconnect.
struct NASRetry: Sendable {
    struct Wait: Sendable {
        let attempt: Int
        let limit: Int
        let seconds: Int
        let delay: Int
        var offline: String?
        var detail: String?
    }
    typealias Waiting = @MainActor @Sendable (Wait?) -> Void

    struct Mount: Hashable, Sendable {
        let path: String
        let device: Int32
        let remote: Bool
        var share: String = ""

        func contains(_ url: URL) -> Bool {
            let name = url.path
            return name == path || name.hasPrefix(path == "/" ? "/" : path + "/")
        }

        // Read the kernel's cached mount table, even when the server is unreachable.
        static func current() -> [Mount] {
            var entries: UnsafeMutablePointer<statfs>?
            let count = getmntinfo_r_np(&entries, MNT_NOWAIT)
            guard count > 0, let entries else { return [] }
            defer { free(entries) }
            return (0..<Int(count)).map { i in
                var info = entries[i]
                let path = withUnsafeBytes(of: &info.f_mntonname) {
                    String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                }
                let source = withUnsafeBytes(of: &info.f_mntfromname) {
                    String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                }
                // Omit any SMB user information from the persisted identifier.
                let share = String(source.split(separator: "@").last ?? "")
                return Mount(path: path, device: info.f_fsid.val.0,
                             remote: info.f_flags & UInt32(MNT_LOCAL) == 0, share: share)
            }
        }
    }

    var monitor: ShareMonitor?
    var mounts: @Sendable () -> [Mount] = Mount.current
    var pause: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    var delays = [5, 15, 30]

    private func volume(_ url: URL, in table: [Mount]) -> Mount? {
        table.filter { $0.contains(url) }.max { $0.path.count < $1.path.count }
    }

    // Only explicit transport/I/O errors qualify. Preserve Cocoa's underlying
    // POSIX error and the actual failed path when only one side is remote.
    private func transient(_ failure: Error, on network: Set<Mount>, table: [Mount]) -> Bool {
        guard !network.isEmpty else { return false }
        var error = failure
        var path: URL?
        for _ in 0..<6 {
            let code: Int32
            if let conversion = error as? ConversionError {
                guard let io = conversion.io else { return false }
                path = io.url
                code = io.code
            } else {
                let ns = error as NSError
                if let url = ns.userInfo[NSURLErrorKey] as? URL { path = url }
                if let name = ns.userInfo[NSFilePathErrorKey] as? String {
                    path = URL(fileURLWithPath: name, isDirectory: false)
                }
                guard ns.domain == NSPOSIXErrorDomain, let number = Int32(exactly: ns.code) else {
                    guard let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
                    error = underlying
                    continue
                }
                code = number
            }
            if let path {
                guard let failed = volume(path, in: table), network.contains(failed) else { return false }
            }
            return [EIO, ESTALE, ETIMEDOUT, ECONNRESET, ECONNABORTED, ECONNREFUSED, EPIPE,
                    ENOTCONN, ENETDOWN, ENETRESET, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH].contains(code)
        }
        return false
    }

    func eligibleForFinalPass(_ error: Error) -> Bool {
        guard let monitor else { return false }
        let table = mounts()
        let network = Set(table.filter { $0.remote && monitor.required[$0.path] == $0.share })
        return transient(error, on: network, table: table)
    }

    func run<Value: Sendable>(locations: [URL], waiting: Waiting,
                              operation: () throws -> Value) async throws -> Value {
        var table = mounts()
        var network = Set(locations.compactMap { volume($0, in: table) }.filter(\.remote))
        var attempt = 0
        while true {
            try WorkControl.checkpoint()
            do {
                return try operation()
            } catch {
                try WorkControl.checkpoint()
                let disconnected = monitor?.offline(in: mounts()) != nil
                if let monitor, disconnected {
                    try await monitor.wait(mounts: mounts, waiting: waiting)
                    table = mounts()
                    network = Set(locations.compactMap { volume($0, in: table) }.filter(\.remote))
                }
                let missing = (error as? ConversionError)?.io?.code == ENOENT ||
                    (error as? CocoaError)?.code == .fileReadNoSuchFile
                guard transient(error, on: network, table: table) || (disconnected && missing) else { throw error }
                // A missing mount must never redirect output to a local folder
                // or a different share occupying the same path.
                repeat {
                    guard attempt < delays.count else { throw error }
                    let delay = delays[attempt]
                    let file = (error as? ConversionError)?.io?.url.path ?? (error as NSError).userInfo[NSFilePathErrorKey] as? String
                    let detail = [file, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
                    attempt += 1
                    do {
                        for seconds in (1...delay).reversed() {
                            try WorkControl.checkpoint()
                            await waiting(Wait(attempt: attempt, limit: delays.count, seconds: seconds, delay: delay, detail: detail))
                            try await pause()
                        }
                    } catch {
                        await waiting(nil)
                        throw error
                    }
                    await waiting(nil)
                    try WorkControl.checkpoint()
                    if let monitor {
                        try await monitor.wait(mounts: mounts, waiting: waiting)
                        table = mounts()
                        network = Set(locations.compactMap { volume($0, in: table) }.filter(\.remote))
                    }
                } while !network.isSubset(of: Set(mounts()))
            }
        }
    }
}

/// A mount point alone is insufficient. A different NAS may be mounted under
/// the same name. Only a reconnect of the original share allows a retry.
struct ShareMonitor: Sendable {
    var required: [String: String]
    var reachable: @Sendable (String) -> Bool = { path in
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        // Some servers prohibit listing the share root but allow access to
        // a child directory. A permission response still proves connectivity.
        guard fd >= 0 else { return errno == EACCES || errno == EPERM }
        defer { close(fd) }
        var info = stat()
        return fstat(fd, &info) == 0
    }

    static func shares(for locations: [URL], mounts: [NASRetry.Mount] = NASRetry.Mount.current()) -> [String: String] {
        var result = [String: String]()
        for m in mounts where m.remote && locations.contains(where: m.contains) {
            result[m.path] = m.share
        }
        return result
    }

    func offline(in table: [NASRetry.Mount]) -> String? {
        for (path, share) in required {
            guard table.contains(where: { $0.remote && $0.path == path && $0.share == share }),
                  reachable(path) else { return path }
        }
        return nil
    }

    func wait(mounts: @Sendable () -> [NASRetry.Mount] = NASRetry.Mount.current,
              checkInterval: Duration = .seconds(3), waiting: NASRetry.Waiting) async throws {
        guard !required.isEmpty else { return }
        var announced = false
        do {
            while let path = offline(in: mounts()) {
                try WorkControl.checkpoint()
                if WorkControl.current?.stopping == true { throw CancellationError() }
                announced = true
                await waiting(.init(attempt: 0, limit: 0, seconds: 0, delay: 0, offline: path))
                try await Task.sleep(for: checkInterval)
            }
        } catch {
            if announced { await waiting(nil) }
            throw error
        }
        if announced { await waiting(nil) }
        try WorkControl.checkpoint()
    }
}
