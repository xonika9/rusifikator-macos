import Foundation
import Observation

protocol ConnectionChecking: Sendable {
    func checkConnection(
        baseURL: URL,
        model: String,
        apiKey: String
    ) async throws
}

extension OpenAICompatibleClient: ConnectionChecking {
    func checkConnection(
        baseURL: URL,
        model: String,
        apiKey: String
    ) async throws {
        try await checkConnection(
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            systemPrompt: FixedSystemPrompt.text
        )
    }
}

@Observable
@MainActor
final class SettingsViewModel {
    enum ConnectionState: Equatable {
        case idle
        case checking
        case success
        case failure(String)
    }

    enum SaveState: Equatable {
        case idle
        case success
        case failure(String)
    }

    struct Feedback: Equatable {
        let text: String
        let isError: Bool
    }

    var draftProviderURL: String {
        didSet {
            guard oldValue != draftProviderURL else { return }
            bindUnboundDraftKeyToCurrentOrigin()
            draftDidChange()
        }
    }
    var draftModel: String {
        didSet {
            guard oldValue != draftModel else { return }
            draftDidChange()
        }
    }
    var draftAPIKey: String {
        didSet {
            guard oldValue != draftAPIKey else { return }
            draftAPIKeyGeneration += 1
            updateDraftKeyOrigin(previousKey: oldValue)
            if !isApplyingLoadedKey {
                draftDidChange()
            }
        }
    }
    var draftPartialPreviewEnabled: Bool {
        didSet {
            guard oldValue != draftPartialPreviewEnabled else { return }
            draftDidChange()
        }
    }
    var showsAPIKey = false

    private(set) var connectionState: ConnectionState = .idle
    private(set) var saveState: SaveState = .idle
    private(set) var loadMessage: String?
    private(set) var loginItemStatus: LoginItemController.Status
    private(set) var loginItemMessage: String?

    private(set) var isSaving = false
    private(set) var isShuttingDown = false

    @ObservationIgnored
    private let store: SettingsStore

    @ObservationIgnored
    private let credentials: any AsyncCredentialStoring

    @ObservationIgnored
    private let connectionChecker: any ConnectionChecking

    @ObservationIgnored
    private let loginItem: LoginItemController

    @ObservationIgnored
    private var connectionTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeConnectionCheckID: UUID?

    @ObservationIgnored
    private var draftAPIKeyOrigin: ProviderOrigin?

    // Loading the stored key is not a user draft edit and must not cancel a
    // connection check that is waiting for this load to finish.
    @ObservationIgnored private var isApplyingLoadedKey = false
    @ObservationIgnored private var draftGeneration = 0
    @ObservationIgnored private var draftAPIKeyGeneration = 0
    @ObservationIgnored private var loadID: UUID?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var didRequestInitialCredentialLoad = false
    @ObservationIgnored private var activeWrite: CredentialWriteOperation?
    @ObservationIgnored private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var feedbackOrder = 0
    @ObservationIgnored private var loadMessageOrder = 0
    @ObservationIgnored private var loginItemMessageOrder = 0
    @ObservationIgnored private var connectionFailureOrder = 0
    @ObservationIgnored private var saveFailureOrder = 0
    @ObservationIgnored private var saveSuccessOrder = 0
    @ObservationIgnored private var failedLoginItemTarget: Bool?
    @ObservationIgnored private var pendingDiscardOnSaveCompletion = false
    @ObservationIgnored private var isApplyingSaveResult = false

    init(
        store: SettingsStore = SettingsStore(),
        credentials: any AsyncCredentialStoring = AsyncCredentialStore(),
        connectionChecker: any ConnectionChecking = OpenAICompatibleClient(),
        loginItem: LoginItemController = LoginItemController()
    ) {
        self.store = store
        self.credentials = credentials
        self.connectionChecker = connectionChecker
        self.loginItem = loginItem

        draftProviderURL = store.providerURLString
        draftPartialPreviewEnabled = store.partialPreviewEnabled
        draftModel = store.model
        loginItemStatus = loginItem.status

        draftAPIKey = ""
    }

    func waitForInitialLoad() async {
        await loadTask?.value
    }

    func settingsDidAppear() {
        refreshLoginItemStatus()
        guard !isShuttingDown else { return }
        if !didRequestInitialCredentialLoad {
            didRequestInitialCredentialLoad = true
            reloadCredential()
            return
        }
        guard loadMessage != nil,
              loadTask == nil,
              !isSaving,
              draftAPIKey.isEmpty
        else { return }
        reloadCredential()
    }

    var canChangeAppliedSettings: Bool { !isSaving && !isShuttingDown }

    var canCheckConnection: Bool {
        connectionState != .checking && canChangeAppliedSettings
    }

    var loginItemIsEnabled: Bool {
        Self.loginItemStatus(loginItemStatus, satisfiesEnabled: true)
    }

    var loginItemRequiresApproval: Bool {
        loginItemStatus == .requiresApproval
    }

    func submit(_ editor: EditorViewModel) {
        guard canChangeAppliedSettings else { return }
        let values: (url: URL, urlString: String, model: String)
        do {
            values = try Self.validatedSettings(
                urlString: store.providerURLString,
                model: store.model
            )
        } catch {
            editor.failSubmission(message: Self.userMessage(for: error))
            return
        }
        editor.submit(
            baseURL: values.url,
            model: values.model,
            partialPreviewEnabled: store.partialPreviewEnabled
        )
    }

    @discardableResult
    func save() async -> Bool {
        guard canChangeAppliedSettings else { return false }
        showsAPIKey = false
        cancelInFlightConnectionCheck()
        let generation = draftGeneration
        let partialPreviewEnabled = draftPartialPreviewEnabled
        let operation = CredentialWriteOperation()
        activeWrite = operation
        isSaving = true
        defer {
            showsAPIKey = false
            finishSaving()
        }
        do {
            let values = try validatedDraft()
            let key = try validatedDraftAPIKey(for: values.url)
            invalidateCredentialLoad()
            let effectiveKey: String
            if !key.isEmpty {
                try await credentials.saveAPIKey(key, for: values.url, operation: operation)
                effectiveKey = key
            } else {
                effectiveKey = try await credentials.apiKey(for: values.url) ?? ""
                guard !isShuttingDown, !Task.isCancelled else {
                    saveState = .idle
                    return false
                }
            }
            store.providerURLString = values.urlString
            store.model = values.model
            store.partialPreviewEnabled = partialPreviewEnabled
            loadMessage = nil
            let unchanged = generation == draftGeneration
            if unchanged {
                applySaveResult {
                    draftProviderURL = values.urlString
                    draftModel = values.model
                    draftPartialPreviewEnabled = partialPreviewEnabled
                    draftAPIKey = effectiveKey
                }
            }
            saveState = unchanged ? .success : .idle
            if unchanged {
                saveSuccessOrder = nextFeedbackOrder()
            }
            return unchanged && !isShuttingDown
        } catch {
            failSave(error)
            return false
        }
    }

    func checkConnection() {
        guard canCheckConnection else {
            return
        }

        if loadTask != nil,
           draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let checkID = UUID()
            let generation = draftGeneration
            let pendingLoad = loadTask
            activeConnectionCheckID = checkID
            connectionState = .checking
            connectionTask = Task { [weak self] in
                await pendingLoad?.value
                guard let self,
                      !Task.isCancelled,
                      self.activeConnectionCheckID == checkID,
                      self.draftGeneration == generation,
                      !self.isShuttingDown
                else { return }
                self.activeConnectionCheckID = nil
                self.connectionTask = nil
                guard !self.isSaving else {
                    self.connectionState = .idle
                    return
                }
                guard self.loadMessage == nil
                    || !self.draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    self.connectionState = .idle
                    return
                }
                self.startConnectionCheck()
            }
            return
        }

        startConnectionCheck()
    }

    private func startConnectionCheck() {
        let values: (url: URL, urlString: String, model: String)
        do {
            values = try validatedDraft()
        } catch {
            failConnection(error)
            return
        }

        let key: String
        do {
            key = try validatedDraftAPIKey(for: values.url)
        } catch {
            failConnection(error)
            return
        }
        let checkID = UUID()
        activeConnectionCheckID = checkID
        connectionState = .checking
        connectionTask = Task { [weak self, connectionChecker] in
            do {
                try await connectionChecker.checkConnection(
                    baseURL: values.url,
                    model: values.model,
                    apiKey: key
                )
                guard !Task.isCancelled else { return }
                self?.finishConnectionCheck(
                    id: checkID,
                    with: .success
                )
            } catch {
                guard !Task.isCancelled else { return }
                self?.finishConnectionCheck(
                    id: checkID,
                    with: .failure(Self.userMessage(for: error))
                )
            }
        }
    }

    func reset() async {
        guard canChangeAppliedSettings else { return }
        invalidateConnectionCheck()
        invalidateCredentialLoad()
        connectionState = .idle
        showsAPIKey = false
        let generation = draftGeneration
        let keyGeneration = draftAPIKeyGeneration
        let operation = CredentialWriteOperation()
        activeWrite = operation
        isSaving = true
        defer { finishSaving() }
        do {
            try await credentials.deleteAPIKey(operation: operation)
            store.reset()
            let unchanged = generation == draftGeneration
            let keyUnchanged = keyGeneration == draftAPIKeyGeneration
            if unchanged {
                applySaveResult {
                    draftProviderURL = store.providerURLString
                    draftModel = store.model
                    draftPartialPreviewEnabled = store.partialPreviewEnabled
                }
            }
            if keyUnchanged {
                applySaveResult {
                    draftAPIKey = ""
                }
            }
            loadMessage = nil
            saveState = unchanged && keyUnchanged ? .success : .idle
            if unchanged && keyUnchanged {
                saveSuccessOrder = nextFeedbackOrder()
            }
        } catch {
            if error as? CredentialStoreError == .partialKeyDeletion,
               keyGeneration == draftAPIKeyGeneration {
                applySaveResult {
                    draftAPIKey = ""
                }
            }
            failSave(error)
        }
    }

    func discardDraftChanges() {
        showsAPIKey = false
        if isSaving {
            if !isShuttingDown {
                pendingDiscardOnSaveCompletion = true
            }
            return
        }
        guard canChangeAppliedSettings else { return }
        applyDiscard()
    }

    private func applyDiscard() {
        invalidateConnectionCheck()
        connectionState = .idle
        saveState = .idle
        draftProviderURL = store.providerURLString
        draftModel = store.model
        draftPartialPreviewEnabled = store.partialPreviewEnabled
        draftAPIKey = ""
        reloadCredential()
    }

    func endSettingsPresentation() {
        showsAPIKey = false
        cancelInFlightConnectionCheck()
        if saveState == .success {
            saveState = .idle
        }
    }

    func hideAPIKey() {
        showsAPIKey = false
    }

    func beginShutdown() {
        isShuttingDown = true
        invalidateCredentialLoad()
        cancelInFlightConnectionCheck()
    }

    func flushStartedSave() async {
        guard activeWrite?.hasStarted == true else { return }
        await withCheckedContinuation { saveWaiters.append($0) }
    }

    private func finishSaving() {
        activeWrite = nil
        isSaving = false
        if pendingDiscardOnSaveCompletion {
            pendingDiscardOnSaveCompletion = false
            if !isShuttingDown {
                applyDiscard()
            }
        }
        let waiters = saveWaiters
        saveWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func invalidateCredentialLoad() {
        loadID = nil
        loadTask?.cancel()
        loadTask = nil
    }

    private func reloadCredential() {
        invalidateCredentialLoad()
        guard !isShuttingDown, let url = URL(string: store.providerURLString) else {
            loadMessage = APIError.invalidURL.localizedDescription
            loadMessageOrder = nextFeedbackOrder()
            return
        }
        let keyGeneration = draftAPIKeyGeneration
        let origin = try? ProviderOrigin(url: url)
        let id = UUID()
        loadID = id
        loadTask = Task { [weak self, credentials] in
            let outcome: Result<String, any Error>
            do { outcome = .success(try await credentials.apiKey(for: url) ?? "") }
            catch { outcome = .failure(error) }
            guard let self, !Task.isCancelled, self.loadID == id else { return }
            self.loadID = nil
            self.loadTask = nil
            switch outcome {
            case let .success(key):
                self.loadMessage = nil
                if self.draftAPIKeyGeneration == keyGeneration,
                   let origin, self.providerOrigin(for: self.draftProviderURL) == origin {
                    let keyChanged = self.draftAPIKey != key
                    self.isApplyingLoadedKey = true
                    defer { self.isApplyingLoadedKey = false }
                    self.draftAPIKey = key
                    self.bindDraftKeyToCurrentOrigin()
                    if keyChanged {
                        switch self.connectionState {
                        case .success, .failure:
                            self.connectionState = .idle
                            self.connectionFailureOrder = 0
                        case .idle, .checking:
                            break
                        }
                    }
                }
            case let .failure(error):
                self.loadMessage = Self.userMessage(for: error)
                self.loadMessageOrder = self.nextFeedbackOrder()
            }
        }
    }

    func refreshLoginItemStatus() {
        let status = loginItem.status
        if loginItemStatus != status {
            loginItemStatus = status
        }
        if loginItemMessage != nil,
           let target = failedLoginItemTarget,
           Self.loginItemStatus(status, satisfiesEnabled: target) {
            loginItemMessage = nil
            failedLoginItemTarget = nil
        }
    }

    func setLoginItemEnabled(_ enabled: Bool) {
        do {
            try loginItem.setEnabled(enabled)
            loginItemStatus = loginItem.status
            loginItemMessage = nil
            failedLoginItemTarget = nil
        } catch {
            loginItemStatus = loginItem.status
            loginItemMessage = Self.userMessage(for: error)
            loginItemMessageOrder = nextFeedbackOrder()
            failedLoginItemTarget = enabled
        }
    }

    func openLoginItemSettings() {
        loginItem.openSystemSettings()
        refreshLoginItemStatus()
    }

    private func validatedDraft() throws -> (url: URL, urlString: String, model: String) {
        try Self.validatedSettings(urlString: draftProviderURL, model: draftModel)
    }

    private static func validatedSettings(
        urlString: String,
        model: String
    ) throws -> (url: URL, urlString: String, model: String) {
        let urlString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlString) else {
            throw APIError.invalidURL
        }
        return (url, urlString, try SubmissionValidator.model(baseURL: url, model: model))
    }

    private func validatedDraftAPIKey(for providerURL: URL) throws -> String {
        let key = try APIKeyValidator.normalized(draftAPIKey)
        guard !key.isEmpty else {
            return key
        }
        guard draftAPIKeyOrigin == (try ProviderOrigin(url: providerURL)) else {
            throw CredentialStoreError.providerOriginMismatch
        }
        return key
    }

    private func bindDraftKeyToCurrentOrigin() {
        updateDraftKeyOrigin(previousKey: "")
    }

    private func bindUnboundDraftKeyToCurrentOrigin() {
        guard draftAPIKeyOrigin == nil,
              !draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        draftAPIKeyOrigin = providerOrigin(for: draftProviderURL)
    }

    private func updateDraftKeyOrigin(previousKey: String) {
        let trimmedCurrent = draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCurrent.isEmpty else {
            draftAPIKeyOrigin = nil
            return
        }
        let trimmedPrevious = previousKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSingleCharacterReplacement = trimmedCurrent.count == 1
            && trimmedPrevious.count > 2
        let isWholesaleReplacement = !trimmedPrevious.isEmpty
            && (isSingleCharacterReplacement
                || (!trimmedCurrent.contains(trimmedPrevious)
                    && !trimmedPrevious.contains(trimmedCurrent)))
        guard trimmedPrevious.isEmpty
                || draftAPIKeyOrigin == nil
                || isWholesaleReplacement
        else {
            return
        }
        draftAPIKeyOrigin = providerOrigin(for: draftProviderURL)
    }

    private func providerOrigin(for urlString: String) -> ProviderOrigin? {
        guard let url = URL(
            string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        ) else {
            return nil
        }
        return try? ProviderOrigin(url: url)
    }

    private func draftDidChange() {
        pendingDiscardOnSaveCompletion = pendingDiscardOnSaveCompletion && isApplyingSaveResult
        draftGeneration += 1
        invalidateConnectionCheck()
        connectionState = .idle
        saveState = .idle
    }

    private func applySaveResult(_ changes: () -> Void) {
        isApplyingSaveResult = true
        changes()
        isApplyingSaveResult = false
    }

    private func cancelInFlightConnectionCheck() {
        invalidateConnectionCheck()
        if connectionState == .checking {
            connectionState = .idle
        }
    }

    private func invalidateConnectionCheck() {
        activeConnectionCheckID = nil
        connectionTask?.cancel()
        connectionTask = nil
    }

    private func finishConnectionCheck(
        id: UUID,
        with state: ConnectionState
    ) {
        guard activeConnectionCheckID == id else {
            return
        }

        activeConnectionCheckID = nil
        connectionTask = nil
        connectionState = state
        if case .failure = state {
            connectionFailureOrder = nextFeedbackOrder()
        }
    }

    private func failConnection(_ error: any Error) {
        connectionState = .failure(Self.userMessage(for: error))
        connectionFailureOrder = nextFeedbackOrder()
    }

    private func failSave(_ error: any Error) {
        saveState = .failure(Self.userMessage(for: error))
        saveFailureOrder = nextFeedbackOrder()
    }

    private func nextFeedbackOrder() -> Int {
        feedbackOrder += 1
        return feedbackOrder
    }

    private static func loginItemStatus(
        _ status: LoginItemController.Status,
        satisfiesEnabled enabled: Bool
    ) -> Bool {
        if enabled {
            return status == .enabled || status == .requiresApproval
        }
        return status == .disabled
    }

    var feedback: Feedback? {
        var latest: (order: Int, feedback: Feedback)?
        func consider(_ order: Int, _ text: String, isError: Bool) {
            if latest == nil || order > latest!.order {
                latest = (order, Feedback(text: text, isError: isError))
            }
        }
        if let message = loadMessage {
            consider(loadMessageOrder, message, isError: true)
        }
        if let message = loginItemMessage {
            consider(loginItemMessageOrder, message, isError: true)
        }
        if case let .failure(message) = connectionState {
            consider(connectionFailureOrder, message, isError: true)
        }
        if case let .failure(message) = saveState {
            consider(saveFailureOrder, message, isError: true)
        } else if saveState == .success {
            consider(saveSuccessOrder, "Настройки сохранены.", isError: false)
        }
        return latest?.feedback
    }

    private static func userMessage(for error: any Error) -> String {
        UserFacingError.message(
            for: error,
            fallback: "Не удалось выполнить действие. Попробуй ещё раз."
        )
    }
}

enum SettingsValidationError: LocalizedError {
    case emptyModel

    var errorDescription: String? {
        "Укажи модель."
    }
}
