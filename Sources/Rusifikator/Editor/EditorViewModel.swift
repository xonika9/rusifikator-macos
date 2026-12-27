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

enum EditorPreviewUpdate: Sendable {
    case snapshot(String)
    case delta(String)
}

protocol EditorAPIClient: Sendable {
    func clean(_ request: EditorRequest, onPreview: @escaping @Sendable (String) -> Void) async throws -> String
    func clean(
        _ request: EditorRequest,
        onPreviewUpdate: @escaping @Sendable (EditorPreviewUpdate) -> Void
    ) async throws -> String
}

extension EditorAPIClient {
    func clean(
        _ request: EditorRequest,
        onPreviewUpdate: @escaping @Sendable (EditorPreviewUpdate) -> Void
    ) async throws -> String {
        try await clean(request) { onPreviewUpdate(.snapshot($0)) }
    }
}

struct OpenAIEditorAPIClient: EditorAPIClient {
    private let client: OpenAICompatibleClient

    init(client: OpenAICompatibleClient = OpenAICompatibleClient()) {
        self.client = client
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

    func clean(
        _ request: EditorRequest,
        onPreviewUpdate: @escaping @Sendable (EditorPreviewUpdate) -> Void
    ) async throws -> String {
        try await client.clean(
            text: request.source,
            baseURL: request.baseURL,
            model: request.model,
            apiKey: request.apiKey,
            systemPrompt: request.systemPrompt,
            requestID: request.id,
            partialPreviewEnabled: request.partialPreviewEnabled,
            onPreviewDelta: { onPreviewUpdate(.delta($0)) }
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

    var copiedConfirmationVisible: Bool {
        copyConfirmation.copiedID != nil
    }

    var copyErrorMessage: String? {
        copyConfirmation.failureMessage
    }

    @ObservationIgnored
    private let credentials: any AsyncCredentialStoring

    @ObservationIgnored
    private let apiClient: any EditorAPIClient

    @ObservationIgnored
    private let copyConfirmation: CopyConfirmation

    @ObservationIgnored
    private let clock: any NetworkClock

    @ObservationIgnored
    private let history: (any HistoryRecording)?

    @ObservationIgnored
    private var requestTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeRequestID: UUID?

    @ObservationIgnored
    private var previewPublication: PreviewPublication?

    @ObservationIgnored
    private let now: @Sendable () -> Date

    @ObservationIgnored
    private var hiddenSince: Date?

    @ObservationIgnored
    private(set) var idleResetIsPending = false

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
        self.copyConfirmation = CopyConfirmation(clipboard: clipboard, clock: clock)
        self.clock = clock
        self.history = history
        self.now = now
    }

    var canSubmit: Bool {
        !isShuttingDown && state != .loading && !trimmedSource.isEmpty
    }

    var canCancel: Bool {
        !isShuttingDown && state == .loading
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
        let credentials = self.credentials
        activeRequestID = id
        previewText = ""
        let publication = PreviewPublication(clock: clock) { [weak self] text in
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
                let result = try await apiClient.clean(request, onPreviewUpdate: { update in
                    guard partialPreviewEnabled else { return }
                    switch update {
                    case let .snapshot(text):
                        publication.receive(text)
                    case let .delta(delta):
                        publication.receiveDelta(delta)
                    }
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
        result = nil
        errorMessage = message
        hideCopyConfirmation()
        state = .error
    }

    func beginShutdown() {
        isShuttingDown = true
        if state == .loading {
            cancel()
        } else {
            invalidateActiveRequest()
        }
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

    private func resetTransientState() {
        result = nil
        errorMessage = nil
        hideCopyConfirmation()
        source = ""
        state = .empty
    }

    func popoverDidHide() {
        hiddenSince = now()
    }

    func popoverWillShow() {
        if let hiddenSince,
           now().timeIntervalSince(hiddenSince) >= Self.idleResetInterval {
            idleResetIsPending = true
        }
        hiddenSince = nil

        guard idleResetIsPending else {
            return
        }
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
        copyConfirmation.copy(result)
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
        copyConfirmation.clear()
    }

    private static func userMessage(for error: any Error) -> String {
        UserFacingError.message(
            for: error,
            fallback: "Не удалось обработать текст. Попробуй ещё раз."
        )
    }
}
