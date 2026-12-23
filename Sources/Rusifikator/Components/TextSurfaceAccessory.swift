import SwiftUI

enum TextSurfaceAccessory {
    static let size: CGFloat = 30
    static let inset: CGFloat = 4
    static let iconSize: CGFloat = 13
    static let veilOverhang: CGFloat = 6

    static func button(isEnabled: Bool) -> TextAccessoryButton {
        TextAccessoryButton(
            size: CGSize(width: size, height: size),
            inset: inset,
            isEnabled: isEnabled
        )
    }
}

extension View {
    func textSurfaceChrome() -> some View {
        self
            .background(AppTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.row))
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.row)
                    .strokeBorder(AppTheme.line, lineWidth: 1)
            }
    }
}

/// Кнопка-иконка поверх текста: те же состояния, что у QuietIconButtonStyle, плюс вуаль.
struct FloatingIconButtonStyle: ButtonStyle {
    let surface: Color

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, surface: surface)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration
        let surface: Color

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            let isActive = isEnabled && (isHovering || configuration.isPressed)
            configuration.label
                .foregroundStyle(QuietIconButtonStyle.foreground(isEnabled: isEnabled, isActive: isActive))
                .background(
                    QuietIconButtonStyle.background(
                        isActive: isActive,
                        isPressed: configuration.isPressed
                    ),
                    in: RoundedRectangle(cornerRadius: AppRadius.control)
                )
                .background {
                    TextSurfaceVeil(surface: surface)
                        .padding(-TextSurfaceAccessory.veilOverhang)
                }
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }
}
