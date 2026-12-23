import SwiftUI

struct TextSurfaceVeil: View {
    let surface: Color

    var body: some View {
        GeometryReader { proxy in
            let diameter = max(proxy.size.width, proxy.size.height)
            RadialGradient(
                stops: [
                    .init(color: surface, location: 0),
                    .init(color: surface, location: Self.solidPortion),
                    .init(color: surface.opacity(0), location: 1)
                ],
                center: .center,
                startRadius: 0,
                endRadius: diameter / 2
            )
        }
        .allowsHitTesting(false)
    }

    private static let solidPortion: CGFloat = 0.56
}
