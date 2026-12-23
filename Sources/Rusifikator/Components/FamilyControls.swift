// Shared design-system controls of Bufer, Kontext, and Rusifikator.
// This file is byte-identical in all three repositories: change it in every one.

import SwiftUI

// MARK: - Buttons

/// A titled button: primary, secondary, or destructive.
struct AppButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case destructive
    }

    enum Size {
        case regular
        case large

        var height: CGFloat { self == .large ? 38 : 30 }
        var radius: CGFloat { self == .large ? AppRadius.row : AppRadius.control }
        var font: Font { self == .large ? AppFont.title : AppFont.label }
    }

    let kind: Kind
    var size: Size = .regular

    init(_ kind: Kind, size: Size = .regular) {
        self.kind = kind
        self.size = size
    }

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(kind: kind, size: size, configuration: configuration)
    }

    private struct StyleBody: View {
        let kind: Kind
        let size: Size
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: size.radius)
            configuration.label
                .font(size.font)
                .lineLimit(1)
                .foregroundStyle(AppButtonStyle.foreground(kind, isEnabled: isEnabled))
                .padding(.horizontal, kind == .secondary ? 10 : 14)
                .frame(height: size.height)
                .background(
                    AppButtonStyle.wash(
                        kind,
                        isEnabled: isEnabled,
                        isHovering: isHovering,
                        isPressed: configuration.isPressed
                    ),
                    in: shape
                )
                .background(
                    AppButtonStyle.background(
                        kind,
                        isEnabled: isEnabled,
                        isHovering: isHovering,
                        isPressed: configuration.isPressed
                    ),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(AppButtonStyle.border(kind, isEnabled: isEnabled), lineWidth: 1)
                }
                .contentShape(shape)
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }

    static func foreground(_ kind: Kind, isEnabled: Bool) -> Color {
        guard isEnabled else { return AppTheme.disabledButtonInk }
        switch kind {
        case .primary:
            return AppTheme.accentButtonInk
        case .secondary:
            return AppTheme.text
        case .destructive:
            return AppTheme.dangerButtonInk
        }
    }

    static func background(
        _ kind: Kind,
        isEnabled: Bool,
        isHovering: Bool,
        isPressed: Bool
    ) -> Color {
        let isActive = isHovering || isPressed
        switch kind {
        case .secondary:
            return isEnabled ? AppTheme.raised : AppTheme.surface
        case .primary:
            guard isEnabled else { return AppTheme.disabledButtonFill }
            return isActive ? AppTheme.accentButtonHover : AppTheme.accentButtonFill
        case .destructive:
            guard isEnabled else { return AppTheme.disabledButtonFill }
            return isActive ? AppTheme.dangerButtonHover : AppTheme.dangerButtonFill
        }
    }

    /// Hover and press wash drawn over the secondary fill.
    static func wash(
        _ kind: Kind,
        isEnabled: Bool,
        isHovering: Bool,
        isPressed: Bool
    ) -> Color {
        guard isEnabled, kind == .secondary else { return .clear }
        if isPressed { return AppTheme.pressedTint }
        return isHovering ? AppTheme.hoverTint : .clear
    }

    static func border(_ kind: Kind, isEnabled: Bool) -> Color {
        guard kind == .secondary else { return .clear }
        return isEnabled ? AppTheme.lineStrong : AppTheme.line
    }
}

/// An icon button with no fill at rest.
struct QuietIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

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
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }

    static func foreground(isEnabled: Bool, isActive: Bool) -> Color {
        guard isEnabled else { return AppTheme.textFaint.opacity(0.45) }
        return isActive ? AppTheme.text : AppTheme.textSoft
    }

    static func background(isActive: Bool, isPressed: Bool) -> Color {
        guard isActive else { return .clear }
        return isPressed ? AppTheme.pressedTint : AppTheme.hoverTint
    }
}

/// A text link at helper size.
struct AppLinkButtonStyle: ButtonStyle {
    enum Role {
        case accent
        case danger
    }

    var role: Role = .accent
    var font: Font = AppFont.helperStrong

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(role: role, font: font, configuration: configuration)
    }

    private struct StyleBody: View {
        let role: Role
        let font: Font
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            let isActive = isEnabled && (isHovering || configuration.isPressed)
            configuration.label
                .font(font)
                .foregroundStyle(color(isActive: isActive))
                .underline(isActive)
                .contentShape(Rectangle())
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }

        private func color(isActive: Bool) -> Color {
            guard isEnabled else { return AppTheme.textFaint }
            switch role {
            case .accent:
                return isActive ? AppTheme.accentHover : AppTheme.accent
            case .danger:
                return AppTheme.danger
            }
        }
    }
}

/// The quiet quit button of a footer bar.
struct QuietQuitButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @State private var isHovering = false

        var body: some View {
            let isActive = isHovering || configuration.isPressed
            configuration.label
                .font(AppFont.label)
                .lineLimit(1)
                .foregroundStyle(isActive ? AppTheme.danger : AppTheme.textSoft)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    isActive ? AppTheme.dangerSoft : .clear,
                    in: RoundedRectangle(cornerRadius: AppRadius.control)
                )
                .pointerStyle(.link)
                .onHover { isHovering = $0 }
        }
    }
}

// MARK: - Structure

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.hairline)
            .frame(height: 1)
    }
}

/// A keyboard key hint; the owning control carries the accessible name.
struct Keycap: View {
    let text: String
    var ink: Color = AppTheme.textSoft

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: AppRadius.keycap))
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.keycap)
                    .strokeBorder(ink.opacity(0.2), lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}

struct SectionLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(AppFont.label)
            .foregroundStyle(AppTheme.textSoft)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A flat card that groups settings rows.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppRadius.card))
    }
}

struct CardDivider: View {
    var body: some View {
        Hairline()
            .padding(.horizontal, AppSpacing.cardInset)
    }
}

/// A settings row title with an optional explanation below it.
struct SettingsRowText: View {
    let title: String
    var detail: String?
    var titleColor: Color = AppTheme.text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(AppFont.row)
                .foregroundStyle(titleColor)

            if let detail {
                Text(detail)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.textFaint)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Inner padding of a card row.
    func settingsRowPadding() -> some View {
        padding(.horizontal, AppSpacing.cardInset)
            .padding(.vertical, AppSpacing.rowVertical)
    }

    /// The compact system switch in the family accent.
    func appSwitch() -> some View {
        labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(AppTheme.accent)
    }
}
