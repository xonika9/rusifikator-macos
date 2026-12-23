import Observation
import SwiftUI

@Observable
@MainActor
final class HistoryCopyConfirmation {
    @ObservationIgnored
    private let confirmation: CopyConfirmation

    var copiedEntryID: HistoryEntry.ID? {
        confirmation.copiedID
    }

    init(
        clipboard: any ClipboardService = SystemClipboardService(),
        clock: any NetworkClock = ContinuousNetworkClock()
    ) {
        confirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
    }

    @discardableResult
    func copy(_ entry: HistoryEntry) -> Bool {
        confirmation.copy(entry.result, id: entry.id)
    }

    func clear() {
        confirmation.clear()
    }
}

struct HistoryRetryButton: View {
    let history: HistoryStore

    var body: some View {
        Button(
            history.isRetryingPersistence
                ? "Повторяю…"
                : "Повторить"
        ) {
            history.retryPersistence()
        }
        .font(.system(size: 10, weight: .medium))
        .buttonStyle(.plain)
        .foregroundStyle(AppTheme.accent)
        .pointerStyle(history.canRetryPersistence ? .link : nil)
        .disabled(!history.canRetryPersistence)
    }
}

struct HistoryView: View {
    private static let previewLineLimit = 3
    private static let rowSpacing: CGFloat = 8
    private static let listBottomInset: CGFloat = 10

    private static let rowHeight: CGFloat = {
        let count = CGFloat(HistoryStore.maximumEntryCount)
        let free = PopoverLayout.height
            - PopoverLayout.headerHeight
            - PopoverLayout.contentTopInset
            - listBottomInset
            - rowSpacing * (count - 1)
        return (free / count).rounded(.down)
    }()

    let history: HistoryStore
    let close: () -> Void
    let openEntry: (HistoryEntry.ID) -> Void

    @State private var clearConfirmationVisible = false
    @State private var clearErrorVisible = false
    @State private var copyConfirmation: HistoryCopyConfirmation

    init(
        history: HistoryStore,
        close: @escaping () -> Void,
        openEntry: @escaping (HistoryEntry.ID) -> Void,
        clipboard: any ClipboardService = SystemClipboardService(),
        clock: any NetworkClock = ContinuousNetworkClock()
    ) {
        self.history = history
        self.close = close
        self.openEntry = openEntry
        _copyConfirmation = State(
            initialValue: HistoryCopyConfirmation(clipboard: clipboard, clock: clock)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            if let message = history.persistenceErrorMessage,
               !clearErrorVisible {
                persistenceError(message)
            }

            if history.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Загружается история")
            } else if history.entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: Self.rowSpacing) {
                        ForEach(history.entries) { entry in
                            historyRow(entry)
                        }
                    }
                    .padding(.top, PopoverLayout.contentTopInset)
                    .padding(.horizontal, 16)
                    .padding(.bottom, Self.listBottomInset)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(AppTheme.window)
        .onDisappear {
            copyConfirmation.clear()
        }
        .confirmationDialog(
            "Очистить всю историю?",
            isPresented: $clearConfirmationVisible
        ) {
            Button("Очистить", role: .destructive) {
                Task {
                    do {
                        try await history.clear()
                    } catch {
                        clearErrorVisible = true
                    }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Локальные записи будут удалены. Текущий черновик не изменится.")
        }
        .alert(
            "Не удалось очистить историю",
            isPresented: $clearErrorVisible
        ) {
            Button("Повторить сохранение") {
                history.retryPersistence()
            }
            .disabled(!history.canRetryPersistence)
            Button("ОК", role: .cancel) {}
        } message: {
            Text("Изменения не удалось полностью сохранить. Записи в этом окне не потеряны.")
        }
    }

    private func persistenceError(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            Text(message)
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textSoft)
                .frame(maxWidth: .infinity, alignment: .leading)

            HistoryRetryButton(history: history)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(AppTheme.raised)
    }

    private var toolbar: some View {
        ScreenHeader(
            title: "История",
            subtitle: "последние \(HistoryStore.maximumEntryCount) обработок"
        ) {
            HeaderIconButton(
                systemImage: "chevron.left",
                size: 14,
                weight: .medium,
                help: "Вернуться к тексту",
                accessibilityLabel: "Вернуться к тексту",
                action: close
            )
        } trailing: {
            HeaderIconButton(
                systemImage: "trash",
                size: 14,
                help: "Очистить историю",
                accessibilityLabel: "Очистить историю"
            ) {
                clearConfirmationVisible = true
            }
            .disabled(!history.canClear)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(AppTheme.textFaint)

            Text("Здесь появятся последние обработанные тексты")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)

            Text("Они хранятся только на этом Mac и не добавляются в новые запросы.")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 250)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func historyRow(_ entry: HistoryEntry) -> some View {
        let date = Self.dateFormatter.string(from: entry.createdAt)
        let characterCount = CharacterCountFormatter.string(
            for: entry.source.count
        )
        let preview = accessibilityPreview(for: entry)

        return Button {
            openEntry(entry.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(date)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppTheme.accent)

                    Spacer()

                    Text(characterCount)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.textFaint)
                }

                Text(entry.result)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(Self.previewLineLimit)
                    .multilineTextAlignment(.leading)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .topLeading
                    )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(height: Self.rowHeight, alignment: .top)
            .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(AppTheme.line, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(date). \(characterCount). \(preview)"
        )
        .accessibilityHint("Открывает исходный и готовый текст")
        .overlay(alignment: .trailing) {
            copyButton(for: entry)
                .padding(.trailing, TextSurfaceAccessory.inset + 2)
        }
    }

    private func copyButton(for entry: HistoryEntry) -> some View {
        CopyTextButton(
            isConfirming: copyConfirmation.copiedEntryID == entry.id,
            surface: AppTheme.raised
        ) {
            copy(entry)
        }
        .accessibilityHint("Копирует готовый текст этой обработки")
    }

    private func copy(_ entry: HistoryEntry) {
        copyConfirmation.copy(entry)
    }

    private func accessibilityPreview(for entry: HistoryEntry) -> String {
        let preview = entry.result.prefix(141)
        return preview.count > 140
            ? "\(preview.dropLast())…"
            : String(preview)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.setLocalizedDateFormatFromTemplate("d MMM, HH:mm")
        return formatter
    }()
}

struct HistoryDetailView: View {
    let entry: HistoryEntry
    let close: () -> Void

    @State private var copyConfirmation: HistoryCopyConfirmation

    init(
        entry: HistoryEntry,
        close: @escaping () -> Void,
        clipboard: any ClipboardService = SystemClipboardService(),
        clock: any NetworkClock = ContinuousNetworkClock()
    ) {
        self.entry = entry
        self.close = close
        _copyConfirmation = State(
            initialValue: HistoryCopyConfirmation(clipboard: clipboard, clock: clock)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            VStack(alignment: .leading, spacing: 0) {
                sectionTitle("Расшифровка")
                readOnlySurface(text: entry.source)
                    .frame(height: 150)

                sectionTitle("Готовый текст")
                    .padding(.top, 12)
                resultSurface
                    .frame(height: 192)

                Label(
                    "Эта запись не меняет текст в редакторе",
                    systemImage: "lock.fill"
                )
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textFaint)
                .frame(height: 30, alignment: .bottomLeading)
            }
            .padding(.horizontal, 16)
            .padding(.top, PopoverLayout.contentTopInset)
            .padding(.bottom, 12)
        }
        .background(AppTheme.window)
        .onDisappear {
            copyConfirmation.clear()
        }
    }

    private var toolbar: some View {
        ScreenHeader(
            title: "Обработка",
            subtitle: Self.dateFormatter.string(from: entry.createdAt),
            leading: {
                HeaderIconButton(
                    systemImage: "chevron.left",
                    size: 14,
                    weight: .medium,
                    help: "Вернуться к истории",
                    accessibilityLabel: "Вернуться к истории",
                    action: close
                )
            }
        )
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(AppTheme.textSoft)
            .frame(height: 22)
    }

    private func readOnlySurface(text: String) -> some View {
        AlignedTextView(
            text: .constant(text),
            isEditable: false,
            accessibilityLabel: "Расшифровка"
        )
        .textSurfaceChrome()
    }

    private var resultSurface: some View {
        AlignedTextView(
            text: .constant(entry.result),
            isEditable: false,
            trailingAccessoryButton: TextSurfaceAccessory.button(isEnabled: true),
            accessibilityLabel: "Готовый текст"
        )
        .overlay(alignment: .topTrailing) {
            CopyTextButton(
                isConfirming: copyConfirmation.copiedEntryID == entry.id,
                surface: AppTheme.surface,
                action: copy
            )
            .padding(TextSurfaceAccessory.inset)
        }
        .textSurfaceChrome()
    }

    private func copy() {
        copyConfirmation.copy(entry)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
