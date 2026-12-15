import SwiftUI

struct CleanupControl: View {
    @Bindable var cleanup: SourceCleanup
    let mode: ArchiveStore.Mode
    let canStart: Bool
    var verified = true
    @State private var showWarnings = false

    private var explanation: String {
        if !verified { return tr("Dafür muss die Ergebnisprüfung aktiviert sein.") }
        switch mode {
        case .disc: return tr("Nur die beim Start ausgewählten WUD- und WUX-Dateien.")
        case .pack: return tr("Nur die eingepackten Ordner für Spiel, Update und DLC. Der Sammelordner bleibt erhalten.")
        case .restore: return tr("Nur die erfolgreich entpackten WUA-Archive. Die neuen Ordner bleiben erhalten.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if canStart {
                HStack {
                    Picker(tr("Originale nach der Prüfung"), selection: $cleanup.mode) {
                        Text(tr("Behalten")).tag(SourceCleanup.Mode.keep)
                        Text(tr("In den Papierkorb")).tag(SourceCleanup.Mode.trash)
                        Text(tr("Endgültig löschen")).tag(SourceCleanup.Mode.delete)
                    }
                    .pickerStyle(.menu).fixedSize().disabled(!verified).help(explanation)
                    if cleanup.mode == .delete {
                        Label(tr("Ohne Papierkorb"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red).font(.callout)
                    }
                }
                if cleanup.mode != .keep || !verified {
                    Text(explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if cleanup.moved > 0 || cleanup.deleted > 0 || !cleanup.warnings.isEmpty {
                HStack {
                    if cleanup.moved > 0 {
                        Label(tr("Im Papierkorb: %@", cleanup.moved), systemImage: "trash")
                            .foregroundStyle(.secondary)
                    }
                    if cleanup.deleted > 0 {
                        Label(tr("Endgültig gelöscht: %@", cleanup.deleted), systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !cleanup.warnings.isEmpty {
                        Button { showWarnings = true } label: {
                            Label(tr("Hinweise: %@", cleanup.warnings.count), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showWarnings) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(tr("Quellen nicht oder nur teilweise entfernt")).font(.headline)
                                ScrollView {
                                    Text(cleanup.warnings.joined(separator: "\n\n"))
                                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }.frame(width: 380, height: 190).padding()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
