import SwiftUI

struct GameIcon<Placeholder: View>: View {
    let artwork: GameArtwork
    let size: CGFloat
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.18, style: .continuous)
        Group {
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
            } else {
                placeholder()
            }
        }
        .frame(width: size, height: size)
        .task(id: artwork) {
            image = nil
            let result = await GameArtworkLoader.shared.image(for: artwork)
            if !Task.isCancelled { image = result }
        }
    }
}
