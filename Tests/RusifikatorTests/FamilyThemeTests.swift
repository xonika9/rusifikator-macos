import AppKit
import SwiftUI
import XCTest
@testable import Rusifikator

/// Guards the design-system core shared by Bufer, Kontext, and Rusifikator.
@MainActor
final class FamilyThemeTests: XCTestCase {
    func testTextAndStatusColorsMeetWCAGAAInLightAndDark() throws {
        let surfaces: [(String, Color)] = [
            ("window", AppTheme.window),
            ("surface", AppTheme.surface),
            ("raised", AppTheme.raised)
        ]
        let inks: [(String, Color)] = [
            ("text", AppTheme.text),
            ("textSoft", AppTheme.textSoft),
            ("textFaint", AppTheme.textFaint),
            ("accent", AppTheme.accent),
            ("warning", AppTheme.warning)
        ]
        var pairs = surfaces.flatMap { surface in
            inks.map { ("\($0.0) on \(surface.0)", $0.1, surface.1) }
        }
        pairs += [
            ("danger on window", AppTheme.danger, AppTheme.window),
            ("danger on surface", AppTheme.danger, AppTheme.surface),
            ("danger on dangerSoft", AppTheme.danger, AppTheme.dangerSoft),
            ("text on dangerSoft", AppTheme.text, AppTheme.dangerSoft),
            ("textSoft on warningSoft", AppTheme.textSoft, AppTheme.warningSoft),
            ("warning on warningSoft", AppTheme.warning, AppTheme.warningSoft),
            ("accent on accentSoft", AppTheme.accent, AppTheme.accentSoft),
            ("accentHover on surface", AppTheme.accentHover, AppTheme.surface)
        ]
        for kind in [AppButtonStyle.Kind.primary, .secondary, .destructive] {
            for (isEnabled, isHovering) in [(true, false), (true, true), (false, false)] {
                pairs.append((
                    "\(kind) button, enabled \(isEnabled), hover \(isHovering)",
                    AppButtonStyle.foreground(kind, isEnabled: isEnabled),
                    AppButtonStyle.background(
                        kind,
                        isEnabled: isEnabled,
                        isHovering: isHovering,
                        isPressed: false
                    )
                ))
            }
        }

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for (label, foreground, background) in pairs {
                let ratio = try contrast(foreground, background, in: name)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name.rawValue): \(label) is \(ratio):1")
            }
        }
    }

    func testPaletteDiffersBetweenLightAndDark() throws {
        for color in [AppTheme.window, AppTheme.surface, AppTheme.raised, AppTheme.text, AppTheme.accent] {
            XCTAssertGreaterThan(
                abs(try luminance(color, in: .aqua) - luminance(color, in: .darkAqua)),
                0.05
            )
        }
    }

    /// AppKit only hands out high-contrast appearances while the system setting is on,
    /// so the test covers the variant choice instead of a constructed appearance.
    func testIncreaseContrastPicksStrongerVariantAndFallsBackToTheme() {
        func pick(_ name: NSAppearance.Name?, highContrast: Bool = true) -> NSColor {
            AppTheme.variant(
                for: name,
                light: .white,
                dark: .black,
                highContrastLight: highContrast ? .red : nil,
                highContrastDark: highContrast ? .blue : nil
            )
        }
        XCTAssertEqual(pick(nil), .white)
        XCTAssertEqual(pick(.aqua), .white)
        XCTAssertEqual(pick(.darkAqua), .black)
        XCTAssertEqual(pick(.accessibilityHighContrastAqua), .red)
        XCTAssertEqual(pick(.accessibilityHighContrastDarkAqua), .blue)
        XCTAssertEqual(pick(.accessibilityHighContrastAqua, highContrast: false), .white)
        XCTAssertEqual(pick(.accessibilityHighContrastDarkAqua, highContrast: false), .black)
    }

    func testDisabledControlsIgnoreHoverAndPress() {
        for kind in [AppButtonStyle.Kind.primary, .secondary, .destructive] {
            XCTAssertEqual(
                AppButtonStyle.background(kind, isEnabled: false, isHovering: true, isPressed: true),
                AppButtonStyle.background(kind, isEnabled: false, isHovering: false, isPressed: false)
            )
            XCTAssertEqual(
                AppButtonStyle.wash(kind, isEnabled: false, isHovering: true, isPressed: true),
                .clear
            )
        }
    }

    // MARK: - WCAG 2.1 helpers

    private func components(_ color: Color, in name: NSAppearance.Name) throws -> [Double] {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB)
        }
        let color = try XCTUnwrap(resolved)
        return [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
    }

    private func luminance(_ color: Color, in name: NSAppearance.Name) throws -> Double {
        let linear = try components(color, in: name).map {
            $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func contrast(_ lhs: Color, _ rhs: Color, in name: NSAppearance.Name) throws -> Double {
        let first = try luminance(lhs, in: name)
        let second = try luminance(rhs, in: name)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}
