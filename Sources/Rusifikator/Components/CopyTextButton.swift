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
        modifier(CopyFailureAlertModifier(message: message, clear: clear))
    }
}

private struct CopyFailureAlertModifier: ViewModifier {
    let message: String?
    let clear: () -> Void

    // The confirmation auto-clears its transient toast state; keep an alert
    // visible until the person dismisses it explicitly.
    @State private var presentedMessage: String?

    func body(content: Content) -> some View {
        content
            .alert(
                "Копирование не удалось",
                isPresented: Binding(
                    get: { presentedMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            dismiss()
                        }
                    }
                )
            ) {
                Button("ОК", role: .cancel, action: dismiss)
            } message: {
                Text(presentedMessage ?? message ?? CopyConfirmation.failedCopyMessage)
            }
            .onChange(of: message, initial: true) { _, newValue in
                if let newValue {
                    presentedMessage = newValue
                }
            }
    }

    private func dismiss() {
        presentedMessage = nil
        clear()
    }
}
