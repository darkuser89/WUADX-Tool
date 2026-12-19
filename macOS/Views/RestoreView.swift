import SwiftUI

struct RestoreView: View {
    @Bindable var store: RestoreStore

    var body: some View {
        VStack(spacing: 15) {
            if store.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "archivebox").font(.system(size: 42, weight: .light))
                        .foregroundStyle(Color.accentColor).padding(.bottom, 6)
                    Text(tr("WUA-Dateien oder Ordner hierher ziehen")).font(.title3.bold())
                    Text(tr("Jeder Ordner erhält den Spielnamen, den Typ und die Titel-ID."))
                    Text(tr("Standardmäßig bleiben die WUA-Dateien erhalten.")).foregroundStyle(.secondary)
                    Button(tr("Dateien oder Ordner auswählen…")) { store.chooseSources() }
                        .controlSize(.large).keyboardShortcut(.defaultAction).padding(.top, 8)
                        .disabled(store.busy)
                }
                .frame(maxWidth: .infinity).frame(height: 232)
                .background(Color.accentColor.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16).stroke(Color.accentColor.opacity(0.48),
                        style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                }
            } else {
                HStack {
                    Text(tr("WUA-Archive")).font(.title3.bold())
                    Text("\(store.entries.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Liste leeren")) { store.reset() }
                    Button(tr("Hinzufügen…")) { store.chooseSources() }
                }.disabled(store.busy)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(store.entries) { entry in
                                row(entry).id(entry.id)
                                if entry.id != store.entries.last?.id { Divider().padding(.horizontal, 14) }
                            }
                        }
                    }
                    .onChange(of: store.current) { _, id in if let id { proxy.scrollTo(id) } }
                    .frame(height: min(310, CGFloat(store.entries.count) * 76))
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if !store.pending.isEmpty {
                    HStack {
                        Image(systemName: "folder")
                        Text(store.directory?.path ?? tr("Neben jeder WUA in einen neuen Ordner"))
                            .lineLimit(1).truncationMode(.middle).help(store.directory?.path ?? "")
                        Spacer()
                        if store.directory != nil { Button(tr("Zurücksetzen")) { store.directory = nil } }
                        Button(tr("Ändern…")) { store.chooseDestination() }
                    }.disabled(store.busy)
                }
            }
            CleanupControl(cleanup: store.cleanup, mode: .restore, canStart: !store.busy && !store.pending.isEmpty)
            BatchView(batch: store.batch, stopping: store.stopping, preparing: store.scanning,
                      retryCount: store.busy ? 0 : store.pending.filter { store.failures[$0.id] != nil }.count) {
                store.start(onlyFailed: true)
            }
            if store.busy {
                HStack {
                    if let retry = store.cleanup.retry {
                        NASRetryView(wait: retry)
                    } else if let progress = store.cleanup.progress {
                        CleanupProgressView(progress: progress)
                    } else {
                        VStack(spacing: 5) {
                            HStack {
                                Text(store.scanning ? tr("Archive einlesen …") :
                                    (store.status?.phase ?? tr("Entpacken vorbereiten …")))
                                Spacer()
                                if let status = store.status {
                                    Text(status.fraction.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit()
                                }
                            }
                            ProgressView(value: store.status?.fraction ?? 0)
                        }
                    }
                    QueueStopControl(stopping: store.stopping, scanning: store.scanning) { store.cancel() }
                }
            } else if !store.entries.isEmpty {
                HStack {
                    if !store.outputs.isEmpty {
                        Button(tr("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting(Array(store.outputs.values)) }
                    } else {
                        Label(tr("Mit SHA-256-Prüfung"), systemImage: "checkmark.shield").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.pending.isEmpty {
                        Text(tr("%@ entpackt und geprüft", store.outputs.count)).bold()
                    } else {
                        Button(store.pending.count == 1 ? tr("WUA entpacken") : tr("%@ WUA-Dateien entpacken", store.pending.count)) {
                            store.start()
                        }.keyboardShortcut(.defaultAction).controlSize(.large)
                    }
                }.frame(height: 38)
            }
        }
        .alert(tr("WUA entpacken"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private func row(_ entry: RestoreStore.Entry) -> some View {
        HStack(spacing: 12) {
            GameIcon(artwork: entry.icon == nil ? .archive(entry.source) : .embedded(entry.icon), size: 52) {
                Image(systemName: "archivebox").font(.title).foregroundStyle(.secondary)
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.source.lastPathComponent).font(.headline).help(entry.source.path).truncationMode(.middle)
                Text(entry.detail).foregroundStyle(.secondary).help(entry.detail)
            }
            Spacer(minLength: 0)
            if let output = store.outputs[entry.id] {
                Button { NSWorkspace.shared.activateFileViewerSelecting([output]) } label: {
                    Label(tr("Geprüft"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }.buttonStyle(.plain).help(output.path).fixedSize()
            } else if store.current == entry.id {
                ProgressView().controlSize(.small)
            } else if let failure = store.failures[entry.id] {
                Button(tr("Fehler")) { store.error = failure }.foregroundStyle(.orange)
            }
            Button { store.remove(entry.id) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.title3).disabled(store.busy)
                .help(tr("Aus Liste entfernen")).accessibilityLabel(tr("Aus Liste entfernen"))
        }
        .lineLimit(1).padding(.horizontal, 14).frame(height: 75)
        .background(Color.accentColor.opacity(store.current == entry.id ? 0.09 : 0))
    }
}
