import SwiftUI

struct CopyTextButton: View {
    let isConfirming: Bool
    /// Поверхность под кнопкой, если она лежит поверх текста. Без неё кнопка обычная.
    var surface: Color?
    let action: () -> Void

    var body: some View {
        if let surface {
            button.buttonStyle(FloatingIconButtonStyle(surface: surface))
        } else {
            button.buttonStyle(QuietIconButtonStyle())
        }
    }

    private var button: some View {
        Button(action: action) {
            Image(systemName: isConfirming ? "checkmark" : "doc.on.doc")
                .font(.system(size: TextSurfaceAccessory.iconSize, weight: .medium))
                .frame(
                    width: TextSurfaceAccessory.size,
                    height: TextSurfaceAccessory.size
                )
                .contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private var title: String {
        isConfirming ? "Скопировано" : "Скопировать готовый текст"
    }
}
