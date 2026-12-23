// Shared popover chrome of Kontext and Rusifikator.
// This file is byte-identical in both repositories: change it in each.

import SwiftUI

enum PopoverLayout {
    static let width: CGFloat = 420
    static let height: CGFloat = 500
    static let headerHeight: CGFloat = 46
    static let contentTopInset: CGFloat = 10
    static let contentWidth: CGFloat = width - AppSpacing.gutter * 2
}

struct HeaderIconButton: View {
    let systemImage: String
    var size: CGFloat = 14
    var weight: Font.Weight = .medium
    let help: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: weight))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietIconButtonStyle())
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ScreenHeader<Leading: View, Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(title)
                    .font(AppFont.title)
                    .foregroundStyle(AppTheme.text)
                    .accessibilityAddTraits(.isHeader)

                Text(subtitle)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.textFaint)
            }
            .lineLimit(1)

            HStack(spacing: 2) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, 10)
        }
        .frame(height: PopoverLayout.headerHeight)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

extension ScreenHeader where Leading == EmptyView {
    init(title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, subtitle: subtitle, leading: { EmptyView() }, trailing: trailing)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String, @ViewBuilder leading: () -> Leading) {
        self.init(title: title, subtitle: subtitle, leading: leading, trailing: { EmptyView() })
    }
}

extension View {
    /// Keeps content on the popover grid even when always-visible system
    /// scroll bars take width away from the scroll view.
    func popoverScrollContent() -> some View {
        frame(width: PopoverLayout.contentWidth, alignment: .leading)
            .padding(.leading, AppSpacing.gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
