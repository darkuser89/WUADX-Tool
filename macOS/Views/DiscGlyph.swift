import SwiftUI

struct DiscGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let ring = AngularGradient(colors: [
                Color(red: 0.13, green: 0.25, blue: 0.82), .cyan, .mint,
                Color(red: 0.19, green: 0.5, blue: 1), .indigo,
                Color(red: 0.76, green: 0.75, blue: 1), .cyan,
                Color(red: 0.13, green: 0.25, blue: 0.82)
            ], center: .center)
            ZStack {
                Circle().fill(ring)
                ForEach(0..<6) { i in
                    Circle().stroke(.white.opacity(0.18), lineWidth: side * 0.007)
                        .padding(side * (0.04 + CGFloat(i) * 0.044))
                }
                Circle().fill(.white.opacity(0.5)).frame(width: side * 0.37)
                Circle().fill(Color(red: 0.09, green: 0.16, blue: 0.44)).frame(width: side * 0.235)
                ZStack {
                    Circle().fill(.linearGradient(colors: [.blue, .indigo], startPoint: .top, endPoint: .bottom))
                    Circle().strokeBorder(.white.opacity(0.55), lineWidth: side * 0.014)
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: side * 0.24, weight: .bold)).foregroundStyle(.white)
                }
                .frame(width: side * 0.48, height: side * 0.48)
                .shadow(color: .black.opacity(0.19), radius: side * 0.035, y: side * 0.02)
                .offset(x: side * 0.31, y: side * 0.31)
            }
            .frame(width: side, height: side)
        }
        .accessibilityHidden(true)
    }
}
