import SwiftUI

struct HairlineDivider: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.text.opacity(0.08))
            .frame(height: 1)
    }
}

struct HeaderIconButton: View {
    let systemImage: String
    let size: CGFloat
    var weight: Font.Weight = .regular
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
    let leading: Leading
    let trailing: Trailing

    init(
        title: String,
        subtitle: String,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.text)

                Text(subtitle)
                    .font(.system(size: 10))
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
        .overlay(alignment: .bottom) { HairlineDivider() }
    }
}

extension ScreenHeader where Leading == EmptyView {
    init(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            leading: { EmptyView() },
            trailing: trailing
        )
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String,
        @ViewBuilder leading: () -> Leading
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            leading: leading,
            trailing: { EmptyView() }
        )
    }
}
