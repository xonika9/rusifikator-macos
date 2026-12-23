import SwiftUI

struct SettingsView: View {
    @Bindable var model: SettingsViewModel
    let updates: UpdateViewModel
    let presentation: PopoverCoordinator.SettingsPresentation
    let close: (PopoverCoordinator.SettingsPresentation) -> Void

    @State private var resetConfirmationVisible = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.section) {
                    Text("Параметры хранятся только на этом Mac. API-ключ лежит в Keychain.")
                        .font(AppFont.helper)
                        .foregroundStyle(AppTheme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)

                    fieldGroup(
                        title: "Адрес API",
                        hint: "Приложение само приведёт адрес к /v1/chat/completions."
                    ) {
                        styledTextField(
                            TextField("https://example.com/v1", text: $model.draftProviderURL)
                                .textContentType(.URL)
                        )
                        .accessibilityLabel("Адрес API")
                        .accessibilityHint("HTTPS-адрес OpenAI-совместимого сервера")
                    }

                    fieldGroup(
                        title: "API-ключ",
                        hint: "Ключ не записывается в настройки или журналы."
                    ) {
                        ZStack(alignment: .trailing) {
                            styledTextField(
                                Group {
                                    if model.showsAPIKey {
                                        TextField("API-ключ", text: $model.draftAPIKey)
                                    } else {
                                        SecureField("API-ключ", text: $model.draftAPIKey)
                                    }
                                },
                                trailingPadding: 38
                            )
                            .accessibilityLabel("API-ключ")

                            Button {
                                model.showsAPIKey.toggle()
                            } label: {
                                Image(systemName: model.showsAPIKey ? "eye.slash" : "eye")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 30, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(QuietIconButtonStyle())
                            .padding(.trailing, 2)
                            .help(model.showsAPIKey ? "Скрыть API-ключ" : "Показать API-ключ")
                            .accessibilityLabel(
                                model.showsAPIKey ? "Скрыть API-ключ" : "Показать API-ключ"
                            )
                        }
                    }

                    fieldGroup(
                        title: "Модель",
                        hint: "Точное имя модели или алиаса у провайдера."
                    ) {
                        styledTextField(
                            TextField("Модель", text: $model.draftModel)
                        )
                    }

                    responseSection
                    generalSection
                }
                .popoverScrollContent()
                .padding(.top, PopoverLayout.contentTopInset)
                .padding(.bottom, AppSpacing.gutter)
            }

            settingsFeedbackBar
            footer
        }
        .background(AppTheme.window)
        .onAppear {
            model.settingsDidAppear()
        }
        .onDisappear {
            model.hideAPIKey()
        }
        .confirmationDialog(
            "Сбросить настройки и удалить API-ключ?",
            isPresented: $resetConfirmationVisible
        ) {
            Button("Сбросить", role: .destructive) {
                Task { await model.reset() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Адрес и модель вернутся к исходным, ключ будет удалён из Keychain.")
        }
    }

    private func cancelEditing() {
        guard model.canChangeAppliedSettings else { return }
        model.discardDraftChanges()
        close(presentation)
    }

    private var toolbar: some View {
        ScreenHeader(
            title: "Настройки",
            subtitle: "OpenAI-совместимый API",
            leading: {
                HeaderIconButton(
                    systemImage: "chevron.left",
                    help: "Вернуться к тексту",
                    accessibilityLabel: "Вернуться к тексту",
                    action: cancelEditing
                )
                .disabled(!model.canChangeAppliedSettings)
            }
        )
    }

    private func fieldGroup<Content: View>(
        title: String,
        hint: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel(title)

            content()

            Text(hint)
                .font(AppFont.helper)
                .foregroundStyle(AppTheme.textFaint)
        }
    }

    private func styledTextField<Field: View>(
        _ field: Field,
        trailingPadding: CGFloat = 10
    ) -> some View {
        field
            .textFieldStyle(.plain)
            .font(AppFont.body)
            .foregroundStyle(AppTheme.text)
            .padding(.leading, 10)
            .padding(.trailing, trailingPadding)
            .frame(height: 34)
            .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: AppRadius.row))
            .overlay {
                RoundedRectangle(cornerRadius: AppRadius.row)
                    .strokeBorder(AppTheme.lineStrong, lineWidth: 1)
            }
    }

    private var responseSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel("Подключение")

            SettingsCard {
                HStack(spacing: 10) {
                    SettingsRowText(title: "Стриминг ответа")

                    Spacer(minLength: 6)

                    Toggle("Стриминг ответа", isOn: $model.draftPartialPreviewEnabled)
                        .appSwitch()
                }
                .settingsRowPadding()

                CardDivider()

                HStack(spacing: 10) {
                    SettingsRowText(
                        title: connectionTitle,
                        detail: "Проверка отправит короткий тестовый запрос.",
                        titleColor: connectionTitleColor
                    )

                    Spacer(minLength: 6)

                    Button(model.connectionState == .checking ? "Проверяю…" : "Проверить") {
                        model.checkConnection()
                    }
                    .buttonStyle(AppButtonStyle(.secondary))
                    .disabled(!model.canCheckConnection)
                }
                .settingsRowPadding()
            }
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.labelToCard) {
            SectionLabel("Система")

            SettingsCard {
                loginItemRow
                CardDivider()
                updateRow
            }
        }
    }

    private var loginItemRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SettingsRowText(title: "Запускать при входе", detail: loginItemDescription)

                Spacer(minLength: 6)

                Toggle(
                    "Запускать при входе",
                    isOn: Binding(
                        get: { model.loginItemIsEnabled },
                        set: { model.setLoginItemEnabled($0) }
                    )
                )
                .appSwitch()
                .disabled(model.loginItemStatus == .unavailable)
            }

            if model.loginItemRequiresApproval {
                Button("Подтвердить в системных настройках") {
                    model.openLoginItemSettings()
                }
                .buttonStyle(AppLinkButtonStyle())
            }
        }
        .settingsRowPadding()
    }

    private var updateRow: some View {
        HStack(spacing: 10) {
            SettingsRowText(title: updateTitle, detail: updateDetail, titleColor: updateTitleColor)

            Spacer(minLength: 6)

            Button(updates.state == .checking ? "Проверяю…" : "Проверить обновления") {
                updates.checkForUpdates()
            }
            .buttonStyle(AppButtonStyle(.secondary))
            .disabled(!updates.canCheck)
        }
        .settingsRowPadding()
    }

    private var updateTitle: String {
        switch updates.state {
        case .preparing:
            "Подготавливаю обновления…"
        case .idle:
            updates.isAvailable ? "Обновления" : "Обновления недоступны"
        case .checking:
            "Проверяю обновления…"
        case .upToDate:
            "Установлена последняя версия"
        case let .available(version):
            "Доступна версия \(version)"
        case .failed:
            "Не удалось проверить обновления"
        }
    }

    private var updateTitleColor: Color {
        switch updates.state {
        case .available, .upToDate:
            AppTheme.accent
        case .failed:
            AppTheme.danger
        case .preparing, .idle, .checking:
            AppTheme.text
        }
    }

    private var updateDetail: String {
        if updates.state == .preparing {
            return "Проверка станет доступна после подготовки."
        }
        if case let .failed(message) = updates.state {
            return message
        }
        if !updates.isAvailable {
            return "Обновления недоступны в этой сборке."
        }
        if case .available = updates.state {
            return "Установку подтвердишь в окне обновления."
        }
        return updates.installedVersionDescription
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Сбросить…", role: .destructive) {
                resetConfirmationVisible = true
            }
            .buttonStyle(AppLinkButtonStyle(role: .danger, font: AppFont.label))
            .disabled(!model.canChangeAppliedSettings)

            Spacer()

            Button("Отмена", action: cancelEditing)
                .buttonStyle(AppButtonStyle(.secondary))
                .disabled(!model.canChangeAppliedSettings)

            Button("Сохранить") {
                Task { if await model.save() { close(presentation) } }
            }
            .buttonStyle(AppButtonStyle(.primary))
            .disabled(!model.canChangeAppliedSettings)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, AppSpacing.gutter)
        .frame(height: AppSpacing.footerHeight)
        .overlay(alignment: .top) { Hairline() }
    }

    @ViewBuilder
    private var settingsFeedbackBar: some View {
        if let feedback = settingsFeedback {
            Text(feedback.text)
                .font(AppFont.helper)
                .foregroundStyle(feedback.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppSpacing.gutter)
                .padding(.vertical, 7)
                .background(AppTheme.window)
                .overlay(alignment: .top) { Hairline() }
                .accessibilityElement(children: .combine)
        }
    }

    private var connectionTitle: String {
        switch model.connectionState {
        case .idle:
            "Соединение не проверено"
        case .checking:
            "Проверяю соединение…"
        case .success:
            "Соединение работает"
        case .failure:
            "Соединение не установлено"
        }
    }

    private var connectionTitleColor: Color {
        switch model.connectionState {
        case .success:
            AppTheme.accent
        case .failure:
            AppTheme.danger
        case .idle, .checking:
            AppTheme.text
        }
    }

    private var loginItemDescription: String {
        switch model.loginItemStatus {
        case .disabled:
            "Автозапуск выключен"
        case .enabled:
            "Значок появится в строке меню"
        case .requiresApproval:
            "macOS ожидает подтверждения"
        case .unavailable:
            "Доступно после установки в «Программы»"
        }
    }

    private var settingsFeedback: (text: String, color: Color)? {
        guard let feedback = model.feedback else { return nil }
        return (feedback.text, feedback.isError ? AppTheme.danger : AppTheme.accent)
    }
}
