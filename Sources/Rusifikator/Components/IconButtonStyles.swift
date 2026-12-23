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
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(AppTheme.line, lineWidth: 1)
            }
    }
}

private struct IconButtonHighlight: View {
    let isHovering: Bool
    let isPressed: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(tint)
    }

    private var tint: Color {
        if isPressed {
            return AppTheme.pressedTint
        }
        return isHovering ? AppTheme.hoverTint : .clear
    }
}

struct QuietIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(iconColor)
                .background {
                    IconButtonHighlight(
                        isHovering: isHovering && isEnabled,
                        isPressed: configuration.isPressed && isEnabled
                    )
                }
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }

        private var iconColor: Color {
            guard isEnabled else {
                return AppTheme.textFaint
            }
            return isHovering || configuration.isPressed
                ? AppTheme.text
                : AppTheme.textSoft
        }
    }
}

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
            configuration.label
                .foregroundStyle(iconColor)
                .background {
                    IconButtonHighlight(
                        isHovering: isHovering && isEnabled,
                        isPressed: configuration.isPressed && isEnabled
                    )
                }
                .background {
                    TextSurfaceVeil(surface: surface)
                        .padding(-TextSurfaceAccessory.veilOverhang)
                }
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }

        private var iconColor: Color {
            guard isEnabled else {
                return AppTheme.textFaint
            }
            if configuration.isPressed {
                return AppTheme.accent
            }
            return isHovering ? AppTheme.text : AppTheme.textSoft
        }
    }
}
