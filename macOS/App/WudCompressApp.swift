import SwiftUI

@main
struct WudCompressApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    @AppStorage(AppLanguage.preference) private var language = AppLanguage.system

    var body: some Scene {
        Window("WudCompress", id: "converter") {
            ContentView(store: delegate.store, archives: delegate.archives, restore: delegate.restore, language: $language)
                .environment(\.locale, Locale(identifier: language.resolved.rawValue))
                .id(language)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(language.text("Dateien oder Ordner hinzufügen…")) {
                    if delegate.archives.mode == .restore { delegate.restore.chooseSources() }
                    else if delegate.archives.mode == .pack { delegate.archives.chooseSources() }
                    else { delegate.store.chooseFiles() }
                }
                    .keyboardShortcut("o")
                    .disabled(delegate.store.stopping || delegate.archives.busy || delegate.restore.busy)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = ConversionStore()
    let archives = ArchiveStore()
    let restore = RestoreStore()

    override init() {
        super.init()
        let root = URL.applicationSupportDirectory.appendingPathComponent("WudCompress/Queues", isDirectory: true)
        store.attach(root.appendingPathComponent("disc.json", isDirectory: false))
        archives.attach(root.appendingPathComponent("pack.json", isDirectory: false))
        restore.attach(root.appendingPathComponent("restore.json", isDirectory: false))
        if !archives.pending.isEmpty { archives.mode = .pack }
        else if !restore.pending.isEmpty { archives.mode = .restore }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.batch.flush()
        archives.batch.flush()
        restore.batch.flush()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if restore.busy {
            restore.afterStop = { NSApp.reply(toApplicationShouldTerminate: true) }
            restore.cancel(immediately: true)
            return .terminateLater
        }
        if archives.busy {
            archives.afterStop = { NSApp.reply(toApplicationShouldTerminate: true) }
            archives.cancel(immediately: true)
            return .terminateLater
        }
        guard store.busy else { return .terminateNow }
        store.afterStop = { NSApp.reply(toApplicationShouldTerminate: true) }
        store.cancel(immediately: true)
        return .terminateLater
    }
}
