import SwiftUI

struct FileDetails: View {
    let file: ConversionStore.Entry
    let store: ConversionStore

    var body: some View {
        HStack(spacing: 12) {
            GameIcon(artwork: .disc(file.source), size: 44) { icon }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.source.lastPathComponent).font(.headline).help(file.source.path)
                if case .failed(let reason) = file.state {
                    Button(reason) { store.error = "\(file.source.lastPathComponent)\n\n\(reason)" }
                        .buttonStyle(.link).help(reason)
                } else if let target = file.destination, let info = file.info {
                    HStack(spacing: 6) {
                        Text(info.diskBytes.formatted(.byteCount(style: .file))).fixedSize()
                        Image(systemName: "arrow.right")
                        Text(file.destinationLabel ?? target.lastPathComponent).help(target.path)
                        if info.compressed {
                            Text(info.originalBytes.formatted(.byteCount(style: .file))).fixedSize()
                        }
                    }
                    .foregroundStyle(.secondary).font(.callout)
                } else {
                    Text(tr("Wird eingelesen …")).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            status.fixedSize()
            if let output = file.output {
                Button { NSWorkspace.shared.activateFileViewerSelecting([output]) } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless).help(tr("Im Finder zeigen")).accessibilityLabel(tr("Im Finder zeigen"))
            }
            Button { store.remove(file.id) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.title3).disabled(store.busy)
                .help(tr("Aus Liste entfernen")).accessibilityLabel(tr("Aus Liste entfernen"))
        }
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 14)
        .frame(height: 64)
        .background(Color.accentColor.opacity(file.state == .running ? 0.09 : 0))
    }

    @ViewBuilder private var icon: some View {
        switch file.state {
        case .running: ProgressView().controlSize(.small)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
        default:
            Image(systemName: file.info?.compressed == true ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                .foregroundStyle(Color.accentColor).font(.title3)
        }
    }

    @ViewBuilder private var status: some View {
        switch file.state {
        case .inspecting: EmptyView()
        case .waiting: Text(file.info?.action ?? "").foregroundStyle(.secondary)
        case .running: Text(tr(store.update?.phase.rawValue ?? "Vorbereiten")).foregroundStyle(Color.accentColor)
        case .finished(let bytes, let verified):
            VStack(alignment: .trailing, spacing: 3) {
                Text(verified ? tr("Geprüft") : tr("Fertig"))
                Text(bytes.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary)
            }
        case .failed: Text(tr("Fehler")).foregroundStyle(.orange)
        }
    }
}
