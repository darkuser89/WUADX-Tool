import SwiftUI

struct ContentView: View {
    @Bindable var store: ConversionStore
    @Bindable var archives: ArchiveStore
    @Bindable var restore: RestoreStore
    @Binding var language: AppLanguage
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Picker(tr("Funktion"), selection: $archives.mode) {
                    Text("WUD ↔ WUX").tag(ArchiveStore.Mode.disc)
                    Text(tr("WUA erstellen")).tag(ArchiveStore.Mode.pack)
                    Text(tr("WUA entpacken")).tag(ArchiveStore.Mode.restore)
                }
                .pickerStyle(.segmented).labelsHidden()
                Spacer(minLength: 0)
                Menu {
                    Picker(tr("Sprache"), selection: $language) {
                        ForEach(AppLanguage.allCases, id: \.self) { option in
                            Text(option.name).tag(option)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Label(language.resolved.name, systemImage: "globe")
                }
                .fixedSize().help(tr("Sprache")).accessibilityLabel(tr("Sprache"))
            }
            .disabled(store.busy || store.scanning || archives.busy || restore.busy)
            if archives.mode == .restore {
                RestoreView(store: restore)
            } else if archives.mode == .pack {
                ArchiveView(store: archives)
            } else {
                folderFilter
                if store.entries.isEmpty && store.hiddenCount == 0 {
                    dropArea
                } else {
                    queue
                    if !store.entries.isEmpty { destination }
                }
                if !store.entries.isEmpty {
                    CleanupControl(cleanup: store.cleanup, mode: .disc,
                                   canStart: !store.busy && store.waitingCount > 0, verified: store.verify)
                }
                if store.scanning {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(tr("Ordner werden durchsucht …"))
                        Spacer()
                        Button(tr("Suche stoppen")) { store.stopSearch() }
                    }
                }
                BatchView(batch: store.batch, stopping: store.stopping, preparing: store.preparing,
                          retryCount: store.failedCount, retry: store.retryFailed)
                if store.busy {
                    progress
                } else if !store.entries.isEmpty && !store.preparing && store.waitingCount == 0 {
                    summary
                } else {
                    HStack {
                        Toggle(tr("Ergebnis überprüfen"), isOn: $store.verify)
                            .help(tr("Vergleicht jede Ausgabe byteweise mit der Quelle."))
                        Spacer()
                        if !store.entries.isEmpty {
                            Button(startLabel) { store.start() }
                                .controlSize(.large).keyboardShortcut(.defaultAction)
                                .disabled(store.preparing || store.waitingCount == 0)
                        }
                    }
                    .frame(height: 38)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(width: 610)
        .contentShape(Rectangle())
        .overlay {
            if hovering {
                RoundedRectangle(cornerRadius: 16).stroke(Color.accentColor, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !store.stopping, !archives.busy, !restore.busy, !urls.isEmpty else { return false }
            if !store.busy && !store.scanning && urls.allSatisfy({ $0.pathExtension.lowercased() == "wua" }) {
                archives.mode = .restore
            }
            if archives.mode == .restore { restore.scan(urls) }
            else if archives.mode == .pack { archives.scan(urls) }
            else { store.enqueue(urls) }
            return true
        } isTargeted: { hovering = $0 && !store.stopping && !archives.busy && !restore.busy }
        .alert("WudCompress", isPresented: Binding(
            get: { store.error != nil }, set: { if !$0 { store.error = nil } }
        )) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private var folderFilter: some View {
        HStack {
            Label(tr("Aus Ordnern"), systemImage: "folder")
            Spacer()
            Picker(tr("Dateityp aus Ordnern"), selection: Binding(
                get: { store.folderFilter }, set: { store.setFolderFilter($0) }
            )) {
                ForEach(ConversionStore.FolderFilter.allCases, id: \.self) { option in
                    Text(tr(option.rawValue)).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 325)
            .disabled(store.busy)
            .help(tr("Filtert nur Dateien aus Ordnern und Unterordnern. Einzeln ausgewählte Dateien bleiben in der Liste."))
        }
    }

    private var startLabel: String {
        if store.preparing { return tr("Dateien werden gelesen …") }
        if store.entries.count == 1 { return store.entries.first?.info?.action ?? tr("Starten") }
        return store.waitingCount == 1 ? tr("1 Datei konvertieren") : tr("%@ Dateien konvertieren", store.waitingCount)
    }

    private var dropArea: some View {
        VStack(spacing: 7) {
            DiscGlyph().frame(width: 68, height: 68).padding(.bottom, 7)
            Text(tr("Dateien oder Ordner hierher ziehen")).font(.title3.bold())
            Text(tr("Die Auswahl oben gilt für Ordner und alle Unterordner.")).foregroundStyle(.secondary)
            Button(tr("Dateien oder Ordner auswählen…")) { store.chooseFiles() }
                .controlSize(.large).keyboardShortcut(.defaultAction).padding(.top, 8)
        }
        .frame(maxWidth: .infinity).frame(height: 218)
        .background(Color.accentColor.opacity(hovering ? 0.12 : 0.035), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).stroke(Color.accentColor.opacity(0.48),
                style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
        }
    }

    private var queue: some View {
        let visible = store.entries
        return VStack(spacing: 12) {
            HStack {
                Text(tr("Warteschlange")).font(.title3.bold())
                Text("\(visible.count)").foregroundStyle(.secondary).monospacedDigit()
                if store.hiddenCount > 0 {
                    Text(tr("· %@ ausgeblendet", store.hiddenCount)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("Liste leeren")) { store.clear() }.disabled(store.busy)
                Button { store.chooseFiles() } label: { Label(tr("Hinzufügen…"), systemImage: "plus") }
                    .disabled(store.stopping)
            }
            if visible.isEmpty {
                VStack(spacing: 8) {
                    Text(tr("Keine passenden Dateien")).font(.headline)
                    Text(tr("Wähle „Beide“, um alle gefundenen Dateien anzuzeigen."))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).frame(height: 130)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else {
                queueList(visible)
            }
        }
    }

    private func queueList(_ visible: [ConversionStore.Entry]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { file in
                        FileDetails(file: file, store: store).id(file.id)
                        if file.id != visible.last?.id { Divider().padding(.leading, 70) }
                    }
                }
            }
            .frame(height: min(320, CGFloat(max(2, visible.count)) * 65))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onChange(of: store.activeIndex) { _, index in
                if let index, visible.indices.contains(index) {
                    reader.scrollTo(visible[index].id)
                }
            }
        }
    }

    private var destination: some View {
        HStack {
            Image(systemName: "folder").foregroundStyle(.secondary)
            if let folder = store.directory {
                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
            } else {
                Text(tr("Im jeweiligen Quellordner speichern"))
            }
            Spacer()
            if store.directory != nil {
                Button(tr("Zurücksetzen")) { store.setDirectory(nil) }
            }
            Button(tr("Ändern…")) { store.chooseFolder() }
        }
        .disabled(store.busy || store.waitingCount == 0)
    }

    private var summary: some View {
        HStack {
            Image(systemName: store.failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(store.failedCount > 0 ? Color.orange : Color.green).font(.title2)
            Text(store.failedCount > 0
                 ? tr("%@ fertig, %@ fehlerhaft", store.outputs.count, store.failedCount)
                 : tr("%@ von %@ fertig", store.outputs.count, store.entries.count)).bold()
            Spacer()
            if !store.outputs.isEmpty {
                Button(tr("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting(store.outputs) }
            }
            Button(tr("Dateien auswählen…")) { store.chooseFiles() }.keyboardShortcut(.defaultAction)
        }
        .frame(height: 38)
    }

    private var progress: some View {
        HStack(spacing: 20) {
            if let retry = store.cleanup.retry {
                NASRetryView(wait: retry)
            } else if let progress = store.cleanup.progress {
                CleanupProgressView(progress: progress)
            } else {
                VStack(spacing: 5) {
                    HStack {
                        if let index = store.activeIndex {
                            Text(tr("Datei %@ von %@ · %@", index + 1, store.entries.count, tr(store.update?.phase.rawValue ?? "Vorbereiten")))
                        } else {
                            Text(tr("Dateien werden gelesen …"))
                        }
                        Spacer()
                        Text((store.update?.fraction ?? 0).formatted(.percent.precision(.fractionLength(1))))
                            .monospacedDigit()
                    }
                    ProgressView(value: store.update?.fraction ?? 0)
                }
            }
            QueueStopControl(stopping: store.stopping, scanning: false) { store.cancel() }
        }
        .frame(height: 38)
    }
}
