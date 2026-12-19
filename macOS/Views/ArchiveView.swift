import SwiftUI

struct ArchiveView: View {
    @Bindable var store: ArchiveStore

    var body: some View {
        VStack(spacing: 15) {
            if store.plans.isEmpty && store.notes.isEmpty {
                VStack(spacing: 7) {
                    DiscGlyph().frame(width: 62, height: 62).padding(.bottom, 6)
                    Text(tr("Spielordner für Cemu hierher ziehen")).font(.title3.bold())
                    Text(tr("Spiel, Update und DLC werden nach Titel-ID und Region zugeordnet."))
                    Text(tr("Für entpackte Titel mit code, content und meta.")).foregroundStyle(.secondary)
                    Button(tr("Ordner auswählen…")) { store.chooseSources() }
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
                    Text(tr("Cemu-Archive")).font(.title3.bold())
                    Text("\(store.plans.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Liste leeren")) { store.reset() }
                    Button(tr("Ordner hinzufügen…")) { store.chooseSources() }
                }.disabled(store.busy)
                if !store.plans.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(store.plans) { plan in
                                    row(plan).id(plan.id)
                                    if plan.id != store.plans.last?.id { Divider().padding(.horizontal, 14) }
                                }
                            }
                        }
                        .onChange(of: store.current) { _, id in if let id { proxy.scrollTo(id) } }
                        .frame(height: min(310, CGFloat(store.plans.count) * 84))
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                if let note = store.notes.first {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(note).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(tr("Details")) { store.error = store.notes.prefix(12).joined(separator: "\n") }
                    }
                }
                if !store.plans.isEmpty {
                    HStack {
                        Image(systemName: "folder")
                        Text(store.directory?.path ?? tr("Zielordner für die WUA-Dateien"))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(store.directory == nil ? tr("Auswählen…") : tr("Ändern…")) { store.chooseDestination() }
                    }.disabled(store.busy)
                }
            }
            CleanupControl(cleanup: store.cleanup, mode: .pack, canStart: !store.busy && !store.pending.isEmpty)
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
                                Text(store.scanning ? tr("Ordner durchsuchen …") :
                                        (store.status?.phase ?? tr("Archiv vorbereiten …")))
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
            } else if !store.plans.isEmpty {
                HStack {
                    if !store.outputs.isEmpty {
                        Button(tr("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting(Array(store.outputs.values)) }
                    } else {
                        Label(tr("Mit vollständiger Prüfung"), systemImage: "checkmark.shield").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.pending.isEmpty && !store.outputs.isEmpty {
                        Text(tr("%@ erstellt und geprüft", store.outputs.count)).bold()
                    } else {
                        Button(store.pending.count > 1 ? tr("%@ WUA-Dateien erstellen", store.pending.count) : tr("WUA erstellen")) {
                            store.start()
                        }.disabled(store.pending.isEmpty).keyboardShortcut(.defaultAction).controlSize(.large)
                    }
                }.frame(height: 38)
            }
        }
        .alert(tr("Cemu-Archiv"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private func row(_ plan: WUAPlan) -> some View {
        HStack(spacing: 12) {
            Toggle(tr("Erstellen"), isOn: Binding(get: { !store.excluded.contains(plan.id) }, set: { enabled in
                if enabled { store.excluded.remove(plan.id) } else { store.excluded.insert(plan.id) }
            })).labelsHidden().disabled(store.busy || store.outputs[plan.id] != nil)
            GameIcon(artwork: GameArtwork(plan), size: 56) {
                Image(systemName: "gamecontroller.fill").font(.title2).foregroundStyle(.secondary)
                    .frame(width: 56, height: 56)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(plan.game.name).font(.headline).truncationMode(.tail).help(plan.game.name)
                    Text(plan.game.regionName).fixedSize().bold().foregroundStyle(Color.accentColor)
                }
                Text(tr("Spiel") + " v\(plan.game.version)   ·   " + (plan.update.map { tr("Update") + " v\($0.version)" } ?? tr("Kein Update")) +
                     "   ·   " + (plan.dlc.map { "DLC v\($0.version)" } ?? tr("Kein DLC")))
                Text(plan.id.uppercased()).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer()
            if let url = store.outputs[plan.id] {
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Label(tr("Geprüft"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }.buttonStyle(.plain).help(url.path)
            } else if store.current == plan.id {
                ProgressView().controlSize(.small)
            } else if let failure = store.failures[plan.id] {
                Button(tr("Fehler")) { store.error = failure }.foregroundStyle(.orange)
            } else {
                Button(tr("Details")) { store.error = plan.titles.map { "\($0.archiveRoot) · \($0.regionName)\n\($0.folder.path)" }.joined(separator: "\n\n") }
            }
        }
        .lineLimit(1).padding(.horizontal, 14).frame(height: 83)
        .background(Color.accentColor.opacity(store.current == plan.id ? 0.09 : 0))
    }
}
