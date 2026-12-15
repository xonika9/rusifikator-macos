import Foundation
import Observation

enum SubmissionValidator {
    static func model(baseURL: URL, model: String) throws -> String {
        _ = try OpenAICompatibleClient.endpoint(for: baseURL)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw SettingsValidationError.emptyModel
        }
        return model
    }
}

struct EditorRequest: Equatable, Sendable {
    let id: UUID
    let source: String
    let baseURL: URL
    let model: String
    let apiKey: String
    let systemPrompt: String
    var partialPreviewEnabled: Bool = false
}

protocol EditorAPIClient: Sendable {
    func clean(_ request: EditorRequest) async throws -> String
    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String
}

extension EditorAPIClient {
    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        try await clean(request)
    }
}

struct OpenAIEditorAPIClient: EditorAPIClient {
    private let client: OpenAICompatibleClient

    init(client: OpenAICompatibleClient = OpenAICompatibleClient()) {
        self.client = client
    }

    func clean(_ request: EditorRequest) async throws -> String {
        try await clean(request, onPreview: { _ in })
    }

    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String {
        try await client.clean(
            text: request.source,
            baseURL: request.baseURL,
            model: request.model,
            apiKey: request.apiKey,
            systemPrompt: request.systemPrompt,
            requestID: request.id,
            partialPreviewEnabled: request.partialPreviewEnabled,
            onPreview: onPreview
        )
    }
}

@Observable
@MainActor
final class EditorViewModel {
    var source = "" {
        didSet {
            sourceDidChange(from: oldValue)
        }
    }

    private(set) var state: EditorState = .empty
    enum LoadingPhase: Equatable { case preparingCredentials, requesting }
    private(set) var loadingPhase: LoadingPhase?
    private(set) var isShuttingDown = false
    private(set) var previewText = ""
    private(set) var result: String?
    private(set) var errorMessage: String?
    private(set) var copiedConfirmationVisible = false

    @ObservationIgnored
    private let credentials: any AsyncCredentialStoring

    @ObservationIgnored
    private let apiClient: any EditorAPIClient

    @ObservationIgnored
    private let clipboard: any ClipboardService

    @ObservationIgnored
    private let history: (any HistoryRecording)?

    @ObservationIgnored
    private var requestTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeRequestID: UUID?

    @ObservationIgnored
    private var previewPublication: PreviewPublication?

    @ObservationIgnored
    private var copyConfirmationID: UUID?

    @ObservationIgnored
    private var copyConfirmationTask: Task<Void, Never>?

    @ObservationIgnored
    private let now: @Sendable () -> Date

    @ObservationIgnored
    private let clock: any NetworkClock

    @ObservationIgnored
    private var hiddenSince: Date?

    @ObservationIgnored
    private(set) var idleResetIsPending = false

    /// How long the popover has to stay closed before the next opening starts
    /// from a clean editor.
    static let idleResetInterval: TimeInterval = 120

    init(
        apiClient: any EditorAPIClient = OpenAIEditorAPIClient(),
        credentials: any AsyncCredentialStoring = AsyncCredentialStore(),
        clipboard: any ClipboardService = SystemClipboardService(),
        history: (any HistoryRecording)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        clock: any NetworkClock = ContinuousNetworkClock()
    ) {
        self.credentials = credentials
        self.apiClient = apiClient
        self.clipboard = clipboard
        self.history = history
        self.now = now
        self.clock = clock
    }

    var canSubmit: Bool {
        !isShuttingDown && requestTask == nil && !trimmedSource.isEmpty
    }

    var canCancel: Bool {
        state == .loading
    }

    var canCopy: Bool {
        state == .success && result != nil
    }

    var canClear: Bool {
        state != .empty || !source.isEmpty
    }

    var isSourceEditable: Bool {
        state != .loading
    }

    func submit(
        baseURL: URL,
        model: String,
        partialPreviewEnabled: Bool = false,
        credentials override: (any AsyncCredentialStoring)? = nil,
        systemPrompt: String = FixedSystemPrompt.text
    ) {
        guard canSubmit else { return }
        let validatedModel: String
        do {
            validatedModel = try SubmissionValidator.model(baseURL: baseURL, model: model)
        } catch {
            failSubmission(message: Self.userMessage(for: error))
            return
        }
        let id = UUID()
        let sourceSnapshot = source
        let credentials = override ?? self.credentials
        activeRequestID = id
        previewText = ""
        let publication = PreviewPublication { [weak self] text in
            guard let self, self.activeRequestID == id, self.state == .loading,
                  !self.isShuttingDown else { return }
            self.previewText = text
        }
        previewPublication = publication
        result = nil
        errorMessage = nil
        hideCopyConfirmation()
        loadingPhase = .preparingCredentials
        state = .loading

        requestTask = Task { [weak self, apiClient] in
            do {
                let key = try await credentials.apiKey(for: baseURL) ?? ""
                try Task.checkCancellation()
                guard let self, self.activeRequestID == id, !self.isShuttingDown else { return }
                guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw APIError.missingAPIKey
                }
                let request = EditorRequest(
                    id: id, source: sourceSnapshot, baseURL: baseURL,
                    model: validatedModel, apiKey: key, systemPrompt: systemPrompt,
                    partialPreviewEnabled: partialPreviewEnabled
                )
                self.loadingPhase = .requesting
                let result = try await apiClient.clean(request, onPreview: { text in
                    if partialPreviewEnabled { publication.receive(text) }
                })
                guard !Task.isCancelled else { return }
                self.finish(id: id, source: sourceSnapshot, with: .success(result))
            } catch {
                guard !Task.isCancelled else { return }
                self?.finish(id: id, source: sourceSnapshot, with: .failure(error))
            }
        }
    }

    func failSubmission(message: String) {
        guard canSubmit else { return }
        invalidateActiveRequest()
        previewText = ""
        result = nil
        errorMessage = message
        hideCopyConfirmation()
        state = .error
    }

    func beginShutdown() {
        isShuttingDown = true
        invalidateActiveRequest()
    }

    func cancel() {
        guard state == .loading else {
            return
        }

        invalidateActiveRequest()
        result = nil
        errorMessage = nil
        hideCopyConfirmation()
        state = .cancelled
    }

    func clear() {
        invalidateActiveRequest()
        idleResetIsPending = false
        resetTransientState()
    }

    /// Drops the working text and every transient marker around it. History is
    /// a separate store and is never touched here.
    private func resetTransientState() {
        result = nil
        errorMessage = nil
        hideCopyConfirmation()
        source = ""
        state = .empty
    }

    /// The popover became hidden. The waiting period is measured with the wall
    /// clock, so time spent with the Mac asleep counts just like any other.
    func popoverDidHide() {
        hiddenSince = now()
    }

    /// The popover is about to be shown again.
    func popoverWillShow() {
        if let hiddenSince,
           now().timeIntervalSince(hiddenSince) >= Self.idleResetInterval {
            idleResetIsPending = true
        }
        hiddenSince = nil

        guard idleResetIsPending else {
            return
        }
        // A request that is already running is never sacrificed for a cleanup:
        // it finishes, lands in history, and the reset waits for the next
        // opening.
        guard state != .loading else {
            return
        }

        idleResetIsPending = false
        resetTransientState()
    }

    func copyResult() {
        guard let result, state == .success else {
            return
        }

        guard clipboard.copy(result) else {
            hideCopyConfirmation()
            return
        }
        copyConfirmationTask?.cancel()
        let confirmationID = UUID()
        copyConfirmationID = confirmationID
        copiedConfirmationVisible = true
        let deadline = clock.now.advanced(by: .seconds(1.5))

        copyConfirmationTask = Task { [weak self, clock] in
            try? await clock.sleep(until: deadline)
            guard !Task.isCancelled else {
                return
            }
            guard self?.copyConfirmationID == confirmationID else {
                return
            }
            self?.copyConfirmationID = nil
            self?.copiedConfirmationVisible = false
            self?.copyConfirmationTask = nil
        }
    }

    private var trimmedSource: String {
        source.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sourceDidChange(from oldValue: String) {
        guard source != oldValue, state != .loading else {
            return
        }

        idleResetIsPending = false
        result = nil
        errorMessage = nil
        hideCopyConfirmation()
        state = trimmedSource.isEmpty ? .empty : .ready
    }

    private func finish(
        id: UUID,
        source: String,
        with outcome: Result<String, any Error>
    ) {
        guard activeRequestID == id else {
            return
        }

        previewPublication?.cancel()
        previewPublication = nil
        previewText = ""
        activeRequestID = nil
        loadingPhase = nil
        requestTask = nil

        switch outcome {
        case let .success(result):
            self.result = result
            errorMessage = nil
            state = .success
            history?.record(source: source, result: result)

        case let .failure(error):
            result = nil
            if error is CancellationError || error as? APIError == .cancelled {
                errorMessage = nil
                state = .cancelled
            } else {
                errorMessage = Self.userMessage(for: error)
                state = .error
            }
        }
    }

    private func invalidateActiveRequest() {
        previewPublication?.cancel()
        previewPublication = nil
        previewText = ""
        activeRequestID = nil
        loadingPhase = nil
        requestTask?.cancel()
        requestTask = nil
    }

    private func hideCopyConfirmation() {
        copyConfirmationTask?.cancel()
        copyConfirmationTask = nil
        copyConfirmationID = nil
        copiedConfirmationVisible = false
    }

    private static func userMessage(for error: any Error) -> String {
        if let error = error as? CredentialStoreError {
            return error.localizedDescription
        }
        if let error = error as? APIError {
            return error.localizedDescription
        }
        if let error = error as? SettingsValidationError {
            return error.localizedDescription
        }
        return "Не удалось обработать текст. Попробуй ещё раз."
    }
}
