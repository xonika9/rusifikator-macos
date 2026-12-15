import SwiftUI

struct EditorView: View {
    private static let textSurfaceHeight: CGFloat = 149

    private static func accessoryButton(isEnabled: Bool) -> TextAccessoryButton {
        TextAccessoryButton(
            size: CGSize(
                width: TextSurfaceAccessory.size,
                height: TextSurfaceAccessory.size
            ),
            inset: TextSurfaceAccessory.inset,
            isEnabled: isEnabled
        )
    }

    @Bindable var editor: EditorViewModel
    let history: HistoryStore
    let settings: SettingsViewModel
    let openHistory: () -> Void
    let openSettings: () -> Void

    @State private var sourceIsFocused = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            VStack(alignment: .leading, spacing: 0) {
                sourceHeader
                sourceEditor
                primaryAction
                resultHeader
                resultSurface
                footer
            }
            .padding(.top, PopoverLayout.contentTopInset)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .background(AppTheme.window)
        .task {
            sourceIsFocused = true
        }
    }

    private var toolbar: some View {
        ScreenHeader(
            title: "Русификатор",
            subtitle: "готовит текст к отправке",
            trailing: {
                Button(action: openHistory) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 14))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietIconButtonStyle())
                .help("История последних обработок")
                .accessibilityLabel("Открыть историю")

                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietIconButtonStyle())
                .keyboardShortcut(",", modifiers: .command)
                .help("Настройки (⌘,)")
                .accessibilityLabel("Открыть настройки")
            }
        )
    }

    private var sourceHeader: some View {
        HStack {
            Text("Расшифровка")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.textSoft)

            Spacer()

            Text(characterCount)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(AppTheme.textFaint)
        }
        .frame(height: 22)
        .padding(.bottom, 4)
    }

    private var sourceEditor: some View {
        AlignedTextView(
            text: $editor.source,
            isFocused: $sourceIsFocused,
            placeholder: "Вставь сюда надиктованный текст…",
            isEditable: editor.isSourceEditable,
            trailingAccessoryButton: Self.accessoryButton(isEnabled: clearIsAvailable),
            accessibilityLabel: "Исходная расшифровка",
            accessibilityHint: "Вставь текст, который нужно обработать"
        )
        .overlay(alignment: .topTrailing) {
            Button {
                editor.clear()
                sourceIsFocused = true
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: TextSurfaceAccessory.iconSize))
                    .frame(
                        width: TextSurfaceAccessory.size,
                        height: TextSurfaceAccessory.size
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(FloatingIconButtonStyle(surface: sourceSurface))
            .disabled(!clearIsAvailable)
            .help("Очистить исходный и готовый текст")
            .accessibilityLabel("Очистить текст")
            .padding(TextSurfaceAccessory.inset)
        }
        .frame(height: Self.textSurfaceHeight)
        .background(sourceSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    sourceIsFocused ? AppTheme.accent : AppTheme.line,
                    lineWidth: sourceIsFocused ? 1.5 : 1
                )
        }
    }

    private var primaryAction: some View {
        Button {
            if editor.canCancel {
                editor.cancel()
                sourceIsFocused = true
            } else {
                settings.submit(editor)
            }
        } label: {
            ZStack {
                Text(primaryActionTitle)
                    .font(.system(size: 13, weight: .semibold))

                if editor.state != .loading {
                    HStack {
                        Spacer()
                        Text("⌘ ↩")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(shortcutColor.opacity(0.35), lineWidth: 1)
                            )
                            .foregroundStyle(shortcutColor)
                    }
                    .padding(.horizontal, 10)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
        }
        .buttonStyle(PrototypePrimaryButtonStyle(state: editor.state))
        .disabled(!primaryActionIsEnabled)
        .keyboardShortcut(.return, modifiers: .command)
        .padding(.top, 10)
        .accessibilityHint(
            editor.canCancel
                ? "Отменяет текущий запрос и сохраняет исходный текст"
                : "Отправляет текущую расшифровку на обработку"
        )
    }

    private var resultHeader: some View {
        Text("Готовый текст")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(AppTheme.textSoft)
            .frame(height: 22)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    @ViewBuilder
    private var resultSurface: some View {
        Group {
            switch editor.state {
            case .loading, .success:
                if editor.state == .success || !editor.previewText.isEmpty {
                    textResult
                } else {
                    loadingResult
                }
            case .error:
                errorResult
            case .cancelled:
                cancelledResult
            case .empty, .ready:
                emptyResult
            }
        }
        .frame(height: Self.textSurfaceHeight)
    }

    private var emptyResult: some View {
        Text("Здесь появится обработанный текст")
            .font(.system(size: 11))
            .foregroundStyle(AppTheme.textFaint)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(
                        AppTheme.line,
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
            }
    }

    private var loadingResult: some View {
        VStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(editor.loadingPhase == .preparingCredentials ? "Читаю ключ…" : "Обрабатываю…")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
            Text(
                editor.loadingPhase == .preparingCredentials
                    ? "Подготовку можно отменить."
                    : "Запрос завершится не позднее чем через \(Int(OpenAICompatibleClient.processingTimeout)) секунд"
            )
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.line, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Текст обрабатывается")
    }

    private var errorResult: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Не удалось обработать текст")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppTheme.danger)

            Text(editor.errorMessage ?? "Проверь настройки и попробуй ещё раз.")
                .font(.system(size: 11))
                .foregroundStyle(Color(red: 0.435, green: 0.290, blue: 0.278))
                .fixedSize(horizontal: false, vertical: true)

            Button("Открыть настройки", action: openSettings)
                .buttonStyle(PrototypeErrorLinkStyle())

            Spacer()
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppTheme.dangerSoft, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.danger.opacity(0.16), lineWidth: 1)
        }
    }

    private var cancelledResult: some View {
        VStack(spacing: 6) {
            Image(systemName: "xmark.circle")
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.textFaint)
            Text("Обработка отменена")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.textSoft)
            Text("Исходный текст остался на месте.")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.line, lineWidth: 1)
        }
    }

    private var textResult: some View {
        AlignedTextView(
            text: .constant(editor.state == .success ? editor.result ?? "" : editor.previewText),
            isEditable: false,
            isSelectable: editor.canCopy,
            preservesScrollPosition: true,
            trailingAccessoryButton: Self.accessoryButton(
                isEnabled: editor.canCopy
            ),
            accessibilityLabel: editor.canCopy
                ? "Готовый текст"
                : "Предварительный текст, копирование недоступно"
        )
        .overlay(alignment: .topTrailing) {
            Group {
                if editor.state == .loading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: TextSurfaceAccessory.size, height: TextSurfaceAccessory.size)
                        .background {
                            TextSurfaceVeil(surface: AppTheme.surface)
                                .padding(-6)
                        }
                        .allowsHitTesting(false)
                        .help("Ответ ещё готовится; копирование пока недоступно")
                        .accessibilityLabel("Ответ ещё готовится")
                } else {
                    CopyTextButton(
                        isConfirming: editor.copiedConfirmationVisible,
                        surface: AppTheme.surface
                    ) {
                        editor.copyResult()
                    }
                    .disabled(!editor.canCopy)
                }
            }
            .padding(TextSurfaceAccessory.inset)
        }
        .background(AppTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.line, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let message = history.persistenceErrorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)

                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textSoft)
                    .lineLimit(1)
                    .help(message)

                Spacer(minLength: 0)

                Button(
                    history.isRetryingPersistence
                        ? "Сохранение…"
                        : "Повторить"
                ) {
                    history.retryPersistence()
                }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.accent)
                .disabled(history.isRetryingPersistence)
            }
            .frame(height: 28)
            .accessibilityElement(children: .contain)
        } else {
            Label(
                "Последние \(HistoryStore.maximumEntryCount) обработок хранятся только на этом Mac",
                systemImage: "lock.fill"
            )
            .font(.system(size: 10))
            .foregroundStyle(AppTheme.textFaint)
            .frame(height: 28, alignment: .bottomLeading)
        }
    }

    /// Пока идёт обработка, кнопка очистки остаётся на месте, но выключена:
    /// исчезающая и появляющаяся кнопка дёргает интерфейс сильнее, чем
    /// неактивная.
    private var clearIsAvailable: Bool {
        editor.canClear && editor.isSourceEditable
    }

    private var sourceSurface: Color {
        editor.isSourceEditable ? AppTheme.raised : AppTheme.surface
    }

    private var characterCount: String {
        CharacterCountFormatter.string(for: editor.source.count)
    }

    private var primaryActionTitle: String {
        switch editor.state {
        case .loading:
            "Отменить"
        case .success:
            "Отправить ещё раз"
        case .error:
            "Повторить"
        case .empty, .ready, .cancelled:
            "Отправить"
        }
    }

    private var primaryActionIsEnabled: Bool {
        Self.primaryActionIsEnabled(
            canSubmit: editor.canSubmit,
            canCancel: editor.canCancel,
            canChangeAppliedSettings: settings.canChangeAppliedSettings
        )
    }

    static func primaryActionIsEnabled(
        canSubmit: Bool,
        canCancel: Bool,
        canChangeAppliedSettings: Bool
    ) -> Bool {
        canCancel || (canSubmit && canChangeAppliedSettings)
    }

    private var shortcutColor: Color {
        primaryActionIsEnabled ? .white.opacity(0.74) : AppTheme.textFaint
    }
}

struct PrototypePrimaryButtonStyle: ButtonStyle {
    let state: EditorState

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(state: state, configuration: configuration)
    }

    private struct StyleBody: View {
        let state: EditorState
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(
                    PrototypePrimaryButtonStyle.foreground(
                        isEnabled: isEnabled,
                        state: state
                    )
                )
                .background(
                    PrototypePrimaryButtonStyle.background(
                        isEnabled: isEnabled,
                        state: state,
                        isHovering: isHovering,
                        isPressed: configuration.isPressed
                    ),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay {
                    if state == .loading {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(AppTheme.lineStrong, lineWidth: 1)
                    }
                }
                .offset(y: configuration.isPressed && isEnabled ? 1 : 0)
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }

    static func foreground(isEnabled: Bool, state: EditorState) -> Color {
        if state == .loading {
            return isEnabled ? AppTheme.text : AppTheme.textFaint
        }
        return isEnabled ? .white : AppTheme.textFaint
    }

    static func background(
        isEnabled: Bool,
        state: EditorState,
        isHovering: Bool,
        isPressed: Bool
    ) -> Color {
        if state == .loading {
            guard isEnabled else { return AppTheme.surface }
            if isPressed { return AppTheme.line }
            return isHovering ? AppTheme.line.opacity(0.55) : AppTheme.surface
        }
        guard isEnabled else { return AppTheme.line }
        return isHovering || isPressed ? AppTheme.accentHover : AppTheme.accent
    }
}

private struct PrototypeErrorLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(AppTheme.danger)
            .underline()
            .opacity(configuration.isPressed ? 0.65 : 1)
            .pointerStyle(.link)
    }
}
