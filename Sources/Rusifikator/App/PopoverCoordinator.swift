import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class PopoverCoordinator {
    enum Page: Equatable {
        case editor
        case history
        case historyDetail(HistoryEntry.ID)
        case settings
    }

    struct SettingsPresentation: Equatable, Sendable {
        let id: UUID
    }

    @ObservationIgnored var onSettingsPresentationBegan: (@MainActor () -> Void)?
    @ObservationIgnored var onSettingsPresentationEnded: (@MainActor () -> Void)?

    private(set) var settingsPresentation: SettingsPresentation?

    var page: Page = .editor {
        didSet {
            let wasSettings = Self.isSettings(oldValue)
            if Self.isSettings(page) {
                if settingsPresentation == nil || !wasSettings {
                    settingsPresentation = SettingsPresentation(id: UUID())
                    onSettingsPresentationBegan?()
                }
            } else if wasSettings || settingsPresentation != nil {
                endSettingsPresentation()
            }
        }
    }

    func endSettingsPresentation() {
        guard settingsPresentation != nil || Self.isSettings(page) else { return }
        settingsPresentation = nil
        onSettingsPresentationEnded?()
    }

    @discardableResult
    func closeSettings(_ presentation: SettingsPresentation) -> Bool {
        guard Self.isSettings(page), settingsPresentation == presentation else {
            return false
        }
        page = .editor
        return true
    }

    private static func isSettings(_ page: Page) -> Bool {
        if case .settings = page { return true }
        return false
    }
}

struct PopoverRootView: View {
    let coordinator: PopoverCoordinator
    @Bindable var editor: EditorViewModel
    let history: HistoryStore
    let settings: SettingsViewModel
    let updates: UpdateViewModel

    var body: some View {
        Group {
            switch coordinator.page {
            case .editor:
                EditorView(
                    editor: editor,
                    history: history,
                    settings: settings,
                    openHistory: {
                        coordinator.page = .history
                    },
                    openSettings: {
                        coordinator.page = .settings
                    }
                )

            case .history:
                historyView

            case let .historyDetail(id):
                if let entry = history.entries.first(where: { $0.id == id }) {
                    HistoryDetailView(
                        entry: entry,
                        close: {
                            coordinator.page = .history
                        }
                    )
                } else {
                    historyView
                }

            case .settings:
                if let presentation = coordinator.settingsPresentation {
                    SettingsView(
                        model: settings,
                        updates: updates,
                        presentation: presentation,
                        close: { presentation in
                            coordinator.closeSettings(presentation)
                        }
                    )
                }
            }
        }
        // Экраны с содержимым фиксированной высоты не дотягиваются до нижнего
        // края окна. Без верхнего выравнивания SwiftUI центрирует такой экран,
        // и панель уезжает вниз на пару точек — на переходах это читается как
        // прыгающая высота шапки.
        .frame(
            width: PopoverLayout.width,
            height: PopoverLayout.height,
            alignment: .top
        )
        .background(AppTheme.window)
    }

    private var historyView: some View {
        HistoryView(
            history: history,
            close: {
                coordinator.page = .editor
            },
            openEntry: { id in
                coordinator.page = .historyDetail(id)
            }
        )
    }
}
