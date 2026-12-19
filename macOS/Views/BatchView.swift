import SwiftUI
import UniformTypeIdentifiers

struct BatchView: View {
    let batch: Batch
    let stopping: Bool
    let preparing: Bool
    let retryCount: Int
    let retry: () -> Void
    @State private var showLog = false
    @State private var exportError: String?

    private func duration(_ time: Double?) -> String {
        guard let time, time.isFinite, time >= 0 else { return "—" }
        let seconds = Int(min(time.rounded(), 86_400_000))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    var body: some View {
        if batch.running || batch.restored || !batch.issues.isEmpty || retryCount > 0 || batch.storageError != nil {
            VStack(alignment: .leading, spacing: 7) {
                if let error = batch.storageError {
                    Label(tr("Warteschlange konnte nicht gespeichert oder geladen werden. %@", error),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                }
                HStack(spacing: 10) {
                    if batch.running {
                        Text(tr("Gesamt · %@ von %@", batch.done.formatted(), batch.total.formatted())).bold()
                        Text(batch.fraction.formatted(.percent.precision(.fractionLength(1)).rounded(rule: .down)))
                        Spacer(minLength: 0)
                        if !stopping {
                            Button {
                                batch.togglePause()
                            } label: {
                                Label(batch.paused ? tr("Fortsetzen") : tr("Pause"),
                                      systemImage: batch.paused ? "play.fill" : "pause.fill")
                            }
                        }
                    } else {
                        if batch.restored { Label(tr("Liste wiederhergestellt"), systemImage: "clock.arrow.circlepath") }
                        Spacer(minLength: 0)
                        if retryCount > 0 {
                            Button(tr("Fehler erneut versuchen (%@)", retryCount), action: retry)
                                .disabled(preparing)
                        }
                    }
                    if !batch.issues.isEmpty {
                        Button { showLog = true } label: {
                            Label(tr("Protokoll"), systemImage: "list.bullet.rectangle")
                        }
                        .sheet(isPresented: $showLog) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(tr("Fehlerprotokoll")).font(.headline)
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 10) {
                                        ForEach(batch.issues.reversed()) { issue in
                                            Text(issue.line).textSelection(.enabled).font(.callout)
                                            Divider()
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if let exportError { Text(exportError).foregroundStyle(.red) }
                                HStack {
                                    Button(tr("Als Text exportieren …")) { export() }
                                    Spacer()
                                    Button("OK") { showLog = false }.keyboardShortcut(.defaultAction)
                                }
                            }.padding(20).frame(width: 520, height: 380)
                        }
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                if batch.running {
                    ProgressView(value: batch.fraction)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        HStack {
                            if batch.paused {
                                Label(tr("Pausiert"), systemImage: "pause.circle")
                            } else if batch.offline {
                                Label(tr("Warte auf Verbindung"), systemImage: "network.slash")
                            } else {
                                Text(tr("Verarbeitung · %@ MB/s", batch.liveRate.formatted(.number.precision(.fractionLength(1)))))
                            }
                            Spacer()
                            if !stopping {
                                Text(tr("Restzeit ca. %@", duration(batch.remaining())))
                            }
                        }.font(.callout).foregroundStyle(.secondary)
                    }
                }
            }.monospacedDigit()
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "WudCompress.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try batch.export(to: url); exportError = nil }
        catch { exportError = error.localizedDescription }
    }
}
