import Foundation
import ImageIO
import UniformTypeIdentifiers

enum GameArtwork: Hashable, Sendable {
    case title(game: URL, update: URL?)
    case disc(URL)
    case embedded(Data?)
    case archive(URL)

    init(_ plan: WUAPlan) {
        self = .title(game: plan.game.folder, update: plan.update?.folder)
    }

    var candidates: [URL] {
        switch self {
        case let .title(game, update):
            return [game, update].compactMap { $0?.appendingPathComponent("meta/iconTex.tga", isDirectory: false) }
        case .embedded, .archive: return []
        case let .disc(url):
            let base = url.deletingPathExtension()
            return ["png", "jpg", "jpeg", "tga"].map { base.appendingPathExtension($0) }
        }
    }
}

// Serialize thumbnail decoding away from the UI, including for large folder drops.
actor GameArtworkLoader {
    static let shared = GameArtworkLoader()

    func image(for artwork: GameArtwork) -> CGImage? {
        if case let .archive(url) = artwork {
            guard let preview = try? WUAExtractor.preview(url), let bytes = preview.icon,
                  let type = UTType(filenameExtension: "tga") else { return nil }
            return decode(bytes, type: type)
        }
        if case let .embedded(bytes) = artwork {
            guard let bytes, let type = UTType(filenameExtension: "tga") else { return nil }
            return decode(bytes, type: type)
        }
        for url in artwork.candidates {
            if Task.isCancelled { return nil }
            if let image = try? thumbnail(url) { return image }
        }
        return nil
    }

    private func thumbnail(_ url: URL) throws -> CGImage? {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let limit = 8 * 1024 * 1024
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, (18...limit).contains(size) else { return nil }

        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: size), data.count == size,
              let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        return decode(data, type: type)
    }

    private func decode(_ data: Data, type: UTType) -> CGImage? {
        let options = [kCGImageSourceTypeIdentifierHint: type.identifier] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetType(source) as String? == type.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height) else { return nil }

        let settings: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return image
    }
}
