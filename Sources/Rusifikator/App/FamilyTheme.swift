// Shared design-system core of Bufer, Kontext, and Rusifikator.
// This file is byte-identical in all three repositories: change it in every one.

import AppKit
import SwiftUI

enum AppTheme {
    // MARK: - Surfaces

    static let window = adaptive(light: srgb(0xFCFCFB), dark: srgb(0x202122))
    static let surface = adaptive(light: srgb(0xF4F5F3), dark: srgb(0x2E3031))
    static let raised = adaptive(light: srgb(0xFFFFFF), dark: srgb(0x3D3F40))

    // MARK: - Text

    static let text = adaptive(light: srgb(0x1D211F), dark: srgb(0xF0F2F0))
    static let textSoft = adaptive(
        light: srgb(0x626864),
        dark: srgb(0xB6BAB7),
        highContrastLight: srgb(0x3F4441),
        highContrastDark: srgb(0xDADDDA)
    )
    static let textFaint = adaptive(
        light: srgb(0x6B716D),
        dark: srgb(0xA8ACA9),
        highContrastLight: srgb(0x474C49),
        highContrastDark: srgb(0xD0D3D0)
    )

    // MARK: - Borders and dividers

    static let line = adaptive(
        light: srgb(0xD9DDD9),
        dark: srgb(0x484C4D),
        highContrastLight: srgb(0x7D837F),
        highContrastDark: srgb(0x9A9F9C)
    )
    static let lineStrong = adaptive(
        light: srgb(0xC6CBC7),
        dark: srgb(0x626768),
        highContrastLight: srgb(0x626864),
        highContrastDark: srgb(0xB6BAB7)
    )
    static let hairline = adaptive(
        light: srgb(0x000000, 0.08),
        dark: srgb(0xFFFFFF, 0.10),
        highContrastLight: srgb(0x000000, 0.35),
        highContrastDark: srgb(0xFFFFFF, 0.40)
    )

    // MARK: - Accent and status

    static let accent = adaptive(light: srgb(0x28715A), dark: srgb(0x5ABC97))
    static let accentHover = adaptive(light: srgb(0x215F4C), dark: srgb(0x7ACFAF))
    static let accentSoft = adaptive(light: srgb(0xE5F1EB), dark: srgb(0x213A2F))
    static let accentButtonFill = adaptive(light: srgb(0x28715A), dark: srgb(0x2B7A60))
    static let accentButtonHover = adaptive(light: srgb(0x215F4C), dark: srgb(0x256B54))
    static let accentButtonInk = Color.white

    static let danger = adaptive(light: srgb(0xA93F38), dark: srgb(0xF2766D))
    static let dangerSoft = adaptive(light: srgb(0xF8E9E7), dark: srgb(0x4A2826))
    static let dangerButtonFill = adaptive(light: srgb(0xA93F38), dark: srgb(0xB93E36))
    static let dangerButtonHover = adaptive(light: srgb(0x8E342E), dark: srgb(0xA3352E))
    static let dangerButtonInk = Color.white

    static let warning = adaptive(light: srgb(0x965C09), dark: srgb(0xFBB94E))
    static let warningSoft = adaptive(light: srgb(0xFDF3DA), dark: srgb(0x47371C))

    static let disabledButtonFill = adaptive(light: srgb(0xE6E9E6), dark: srgb(0x353839))
    static let disabledButtonInk = adaptive(light: srgb(0x5A605C), dark: srgb(0xA8ACA9))

    // MARK: - Interaction washes

    static let hoverTint = text.opacity(0.06)
    static let pressedTint = text.opacity(0.10)

    // MARK: - Builders

    static func srgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// A color that resolves per appearance, including the system Increase Contrast variants.
    static func adaptive(
        light: NSColor,
        dark: NSColor,
        highContrastLight: NSColor? = nil,
        highContrastDark: NSColor? = nil
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .aqua,
                .darkAqua,
                .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua
            ])
            return variant(
                for: match,
                light: light,
                dark: dark,
                highContrastLight: highContrastLight,
                highContrastDark: highContrastDark
            )
        })
    }

    static func variant(
        for match: NSAppearance.Name?,
        light: NSColor,
        dark: NSColor,
        highContrastLight: NSColor?,
        highContrastDark: NSColor?
    ) -> NSColor {
        switch match {
        case .darkAqua:
            dark
        case .accessibilityHighContrastAqua:
            highContrastLight ?? light
        case .accessibilityHighContrastDarkAqua:
            highContrastDark ?? dark
        default:
            light
        }
    }
}

/// Text scale. SF Symbol sizes are set where the symbol is used.
enum AppFont {
    /// Screen titles, modal card titles, and large buttons.
    static let title = Font.system(size: 13, weight: .semibold)
    /// Primary content: editor text, list rows.
    static let content = Font.system(size: 13)
    /// Settings row titles and compact actions.
    static let row = Font.system(size: 12, weight: .medium)
    /// Explanatory text and input fields.
    static let body = Font.system(size: 12)
    /// Section labels and regular buttons.
    static let label = Font.system(size: 11, weight: .semibold)
    /// Secondary labels in lists and tables.
    static let caption = Font.system(size: 11, weight: .medium)
    /// Statuses, hints, and version text.
    static let helper = Font.system(size: 10)
    /// Links and emphasized statuses at helper size.
    static let helperStrong = Font.system(size: 10, weight: .medium)
}

enum AppRadius {
    static let keycap: CGFloat = 5
    static let control: CGFloat = 7
    static let row: CGFloat = 8
    static let card: CGFloat = 10
}

enum AppSpacing {
    static let labelToCard: CGFloat = 5
    static let cardInset: CGFloat = 10
    static let rowVertical: CGFloat = 9
    static let section: CGFloat = 16
    static let gutter: CGFloat = 16
    static let footerHeight: CGFloat = 44
}
