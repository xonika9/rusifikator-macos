import SwiftUI

struct EditorView: View {
    private static let textSurfaceHeight: CGFloat = 149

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
            .padding(.horizontal, AppSpacing.gutter)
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
            subtitle: "Готовит текст к отправке",
            trailing: {
                HeaderIconButton(
                    systemImage: "clock.arrow.circlepath",
                    help: "История последних обработок",
                    accessibilityLabel: "Открыть историю",
                    action: openHistory
                )

                HeaderIconButton(
                    systemImage: "gearshape",
                    help: "Настройки (⌘,)",
                    accessibilityLabel: "Открыть настройки",
                    action: openSettings
                )
                .keyboardShortcut(",", modifiers: .command)
            }
        )
    }

    private var sourceHeader: some View {
        HStack {
            SectionLabel("Расшифровка")

            Spacer()

            Text(characterCount)
                .font(AppFont.helper)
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
            trailingAccessoryButton: TextSurfaceAccessory.button(isEnabled: clearIsAvailable),
            accessibilityLabel: "Исходная расшифровка",
            accessibilityHint: "Вставь текст, который нужно обработать"
        )
        .overlay(alignment: .topTrailing) {
            Button {
                editor.clear()
                sourceIsFocused = true
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: TextSurfaceAccessory.iconSize, weight: .medium))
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
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.row))
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.row)
                .strokeBorder(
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

                if editor.state != .loading {
                    HStack {
                        Spacer()
                        HStack(spacing: 3) {
                            Keycap(text: "⌘", ink: shortcutColor)
                            Keycap(text: "↩", ink: shortcutColor)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AppButtonStyle(editor.state == .loading ? .secondary : .primary, size: .large))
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
        SectionLabel("Готовый текст")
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
            .font(AppFont.content)
            .foregroundStyle(AppTheme.textFaint)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppRadius.row))
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.row)
                    .strokeBorder(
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
                .font(AppFont.row)
                .foregroundStyle(AppTheme.textSoft)
            Text(
                editor.loadingPhase == .preparingCredentials
                    ? "Подготовку можно отменить."
                    : "Запрос завершится не позднее чем через \(Int(OpenAICompatibleClient.processingTimeout)) секунд"
            )
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .textSurfaceChrome()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Текст обрабатывается")
    }

    private var errorResult: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Не удалось обработать текст")
                .font(AppFont.row)
                .foregroundStyle(AppTheme.danger)

            Text(editor.errorMessage ?? "Проверь настройки и попробуй ещё раз.")
                .font(AppFont.body)
                .foregroundStyle(AppTheme.text)
                .fixedSize(horizontal: false, vertical: true)

            Button("Открыть настройки", action: openSettings)
                .buttonStyle(AppLinkButtonStyle(role: .danger, font: AppFont.label))

            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppTheme.dangerSoft, in: RoundedRectangle(cornerRadius: AppRadius.row))
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.row)
                .strokeBorder(AppTheme.danger.opacity(0.25), lineWidth: 1)
        }
    }

    private var cancelledResult: some View {
        VStack(spacing: 6) {
            Image(systemName: "xmark.circle")
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.textFaint)
            Text("Обработка отменена")
                .font(AppFont.row)
                .foregroundStyle(AppTheme.textSoft)
            Text("Исходный текст остался на месте.")
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .textSurfaceChrome()
    }

    private var textResult: some View {
        AlignedTextView(
            text: .constant(editor.state == .success ? editor.result ?? "" : editor.previewText),
            isEditable: false,
            isSelectable: editor.canCopy,
            preservesScrollPosition: true,
            trailingAccessoryButton: TextSurfaceAccessory.button(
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
                                .padding(-TextSurfaceAccessory.veilOverhang)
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
        .textSurfaceChrome()
    }

    @ViewBuilder
    private var footer: some View {
        if let message = editor.copyErrorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(AppTheme.danger)

                Text(message)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.danger)
                    .lineLimit(1)
                    .help(message)

                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .accessibilityElement(children: .combine)
        } else if let message = history.persistenceErrorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(AppTheme.warning)

                Text(message)
                    .font(AppFont.helper)
                    .foregroundStyle(AppTheme.textSoft)
                    .lineLimit(1)
                    .help(message)

                Spacer(minLength: 0)

                HistoryRetryButton(history: history)
            }
            .frame(height: 28)
            .accessibilityElement(children: .contain)
        } else {
            Label(
                "Последние \(HistoryStore.maximumEntryCount) обработок хранятся только на этом Mac",
                systemImage: "lock.fill"
            )
            .font(AppFont.helper)
            .foregroundStyle(AppTheme.textFaint)
            .frame(height: 28, alignment: .bottomLeading)
        }
    }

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
        primaryActionIsEnabled ? AppTheme.accentButtonInk : AppTheme.disabledButtonInk
    }
}
