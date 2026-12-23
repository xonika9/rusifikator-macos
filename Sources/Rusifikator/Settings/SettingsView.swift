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
                VStack(alignment: .leading, spacing: 0) {
                    Text("Параметры хранятся только на этом Mac. API-ключ лежит в Keychain.")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 13)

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
                                    .font(.system(size: 13))
                                    .frame(width: 30, height: 30)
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

                    streamingRow
                    loginItemRow
                    connectionPanel
                    updatePanel

                }
                .padding(.top, PopoverLayout.contentTopInset)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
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
                    size: 14,
                    weight: .medium,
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
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.textSoft)
                .padding(.bottom, 5)

            content()

            Text(hint)
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
                .padding(.top, 4)
        }
        .padding(.bottom, 12)
    }

    private func styledTextField<Field: View>(
        _ field: Field,
        trailingPadding: CGFloat = 9
    ) -> some View {
        field
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(AppTheme.text)
            .padding(.leading, 9)
            .padding(.trailing, trailingPadding)
            .frame(height: 34)
            .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(AppTheme.line, lineWidth: 1)
            }
    }

    private var streamingRow: some View {
        HStack(spacing: 18) {
            Text("Стриминг ответа")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.text)

            Spacer()

            Toggle("Стриминг ответа", isOn: $model.draftPartialPreviewEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(AppTheme.accent)
        }
        .frame(minHeight: 42)
    }

    private var loginItemRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Запускать при входе")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.text)

                    Text(loginItemDescription)
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.textFaint)
                }

                Spacer()

                Toggle(
                    "Запускать при входе",
                    isOn: Binding(
                        get: { model.loginItemIsEnabled },
                        set: { model.setLoginItemEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(AppTheme.accent)
                .disabled(model.loginItemStatus == .unavailable)
            }
            .frame(minHeight: 42)

            if model.loginItemRequiresApproval {
                Button("Подтвердить в системных настройках") {
                    model.openLoginItemSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .pointerStyle(.link)
                .padding(.bottom, 6)
            }
        }
        .padding(.vertical, 2)
        .overlay(alignment: .top) { HairlineDivider() }
        .overlay(alignment: .bottom) { HairlineDivider() }
        .padding(.bottom, 13)
    }

    private var connectionPanel: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(connectionTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(connectionTitleColor)

                Text("Проверка отправит короткий тестовый запрос.")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textSoft)
            }

            Spacer()

            Button(model.connectionState == .checking ? "Проверяю…" : "Проверить") {
                model.checkConnection()
            }
            .buttonStyle(SettingsSecondaryButtonStyle())
            .disabled(!model.canCheckConnection)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private var updatePanel: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(updateTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(updateTitleColor)

                Text(updateDetail)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Button(updates.state == .checking ? "Проверяю…" : "Проверить обновления") {
                updates.checkForUpdates()
            }
            .buttonStyle(SettingsSecondaryButtonStyle())
            .disabled(!updates.canCheck)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 10)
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
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(AppTheme.danger)
            .pointerStyle(model.canChangeAppliedSettings ? .link : nil)
            .disabled(!model.canChangeAppliedSettings)

            Spacer()

            Button("Отмена", action: cancelEditing)
                .buttonStyle(SettingsSecondaryButtonStyle())
                .disabled(!model.canChangeAppliedSettings)

            Button("Сохранить") {
                Task { if await model.save() { close(presentation) } }
            }
            .buttonStyle(SettingsSaveButtonStyle())
            .disabled(!model.canChangeAppliedSettings)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .overlay(alignment: .top) { HairlineDivider() }
    }

    @ViewBuilder
    private var settingsFeedbackBar: some View {
        if let feedback = settingsFeedback {
            Text(feedback.text)
                .font(.system(size: 10))
                .foregroundStyle(feedback.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(AppTheme.window)
                .overlay(alignment: .top) { HairlineDivider() }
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

struct SettingsSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    SettingsSecondaryButtonStyle.foreground(isEnabled: isEnabled)
                )
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    SettingsSecondaryButtonStyle.background(
                        isEnabled: isEnabled,
                        isHovering: isHovering,
                        isPressed: configuration.isPressed
                    ),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(
                            SettingsSecondaryButtonStyle.border(isEnabled: isEnabled),
                            lineWidth: 1
                        )
                }
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }

    static func foreground(isEnabled: Bool) -> Color {
        isEnabled ? AppTheme.text : AppTheme.textFaint
    }

    static func background(
        isEnabled: Bool,
        isHovering: Bool,
        isPressed: Bool
    ) -> Color {
        guard isEnabled else { return AppTheme.surface }
        return isHovering || isPressed ? AppTheme.surface : AppTheme.raised
    }

    static func border(isEnabled: Bool) -> Color {
        isEnabled ? AppTheme.lineStrong : AppTheme.line
    }
}

struct SettingsSaveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    SettingsSaveButtonStyle.foreground(isEnabled: isEnabled)
                )
                .padding(.horizontal, 14)
                .frame(minWidth: 92, minHeight: 32)
                .background(
                    SettingsSaveButtonStyle.background(
                        isEnabled: isEnabled,
                        isHovering: isHovering,
                        isPressed: configuration.isPressed
                    ),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .offset(y: configuration.isPressed && isEnabled ? 1 : 0)
                .pointerStyle(isEnabled ? .link : nil)
                .onHover { isHovering = $0 }
        }
    }

    static func foreground(isEnabled: Bool) -> Color {
        isEnabled ? .white : AppTheme.textFaint
    }

    static func background(
        isEnabled: Bool,
        isHovering: Bool,
        isPressed: Bool
    ) -> Color {
        guard isEnabled else { return AppTheme.line }
        return isHovering || isPressed ? AppTheme.accentHover : AppTheme.accent
    }
}
