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

extension View {
    func copyFailureAlert(
        _ message: String?,
        clear: @escaping () -> Void
    ) -> some View {
        alert(
            "Копирование не удалось",
            isPresented: Binding(
                get: { message != nil },
                set: { isPresented in
                    if !isPresented {
                        clear()
                    }
                }
            )
        ) {
            Button("ОК", role: .cancel, action: clear)
        } message: {
            Text(message ?? CopyConfirmation.failedCopyMessage)
        }
    }
}
