import SwiftUI

struct CopyTextButton: View {
    let isConfirming: Bool
    let surface: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isConfirming ? "checkmark" : "doc.on.doc")
                .font(.system(size: TextSurfaceAccessory.iconSize))
                .frame(
                    width: TextSurfaceAccessory.size,
                    height: TextSurfaceAccessory.size
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(FloatingIconButtonStyle(surface: surface))
        .help(title)
        .accessibilityLabel(title)
    }

    private var title: String {
        isConfirming ? "Скопировано" : "Скопировать готовый текст"
    }
}
