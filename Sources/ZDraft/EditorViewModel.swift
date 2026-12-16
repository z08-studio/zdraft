import AppKit
import Combine
import Foundation
import ZDraftCore

enum SourceDraftAction {
    case polish
    case translate
}

enum SessionRenameTarget: Equatable {
    case sidebar(UUID)
    case header(UUID)

    var sessionID: UUID {
        switch self {
        case let .sidebar(id), let .header(id): id
        }
    }
}

struct MessageToDoChange: Equatable {
    let draftID: UUID
    let previous: TimeInterval?
    let current: TimeInterval?
}

struct MessageToDoItem: Identifiable {
    let draft: SourceDraft
    let sessionTitle: String
    let markedAt: TimeInterval
    var id: UUID { draft.id }
}

struct ArchivedDraftUndo: Equatable {
    let restoredDraft: SourceDraft
    let beforeDraftID: UUID?
    let wasSelected: Bool
}

struct QuickSwitchItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case session(UUID)
        case toDo(UUID)
        case draft(UUID)
    }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let systemImage: String
    let isToDo: Bool
}

enum PolishStatusTone {
    case information
    case success
    case warning
}

@MainActor
final class EditorViewModel: ObservableObject {
    @Published var inputText = "" {
        didSet {
            // An editor that is being detached may still deliver a final binding update.
            // A workspace without a selected message must never acquire orphaned text.
            guard selectedSourceDraftID != nil || isChangingSourceDraft else {
                if !inputText.isEmpty { inputText = "" }
                return
            }
            captureLargeReplacementSnapshotIfNeeded(
                previousText: oldValue,
                currentText: inputText
            )
            // Published collection changes arrive before the store finishes switching its selection.
            if !isChangingSourceDraft {
                sourceDraftStore?.updateSelectedDraftText(inputText)
            }
            if oldValue != inputText {
                translationNotice = nil
                dismissWritingAccessMessage()
            }
            if oldValue != inputText { cancelInputPolishIfNeededForUserEdit() }
            if !hasDraftContent {
                if let selectedSourceDraftID { draftsShowingTranslation.remove(selectedSourceDraftID) }
                cancelTranslation()
                errorMessage = nil
            } else if oldValue != inputText, hasActiveTranslationRequest {
                invalidateTranslationRequest()
            }
            updateOutputFreshness()
        }
    }

    @Published private(set) var draftHistory: [DraftHistoryEntry] = []
    @Published private(set) var archivedMessageCount: Int?
    @Published private(set) var hasMoreDraftHistory = false
    @Published private(set) var draftHistoryError: String?
    @Published private(set) var isSearchingDraftHistory = false
    @Published var draftHistoryQuery = "" {
        didSet {
            guard oldValue != draftHistoryQuery else { return }
            reloadDraftHistory(debounce: true)
        }
    }
    private var draftHistorySearchTask: Task<Void, Never>?
    var isFilteringDraftHistory: Bool {
        !draftHistoryQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    @Published private(set) var draftStorageError: String?
    var commitDraftEditing: (() -> Bool)?
    var isSourceEditorReady: ((UUID) -> Bool)?
    // The cached editor performs Polish through its native undo manager. A missing hook
    // supports model-only use; a hook that declines must never be bypassed by replacement.
    var applyPolishedText: ((UUID, String, String) -> Bool)?
    var undoPolishedText: ((UUID, String, String) -> Bool)?
    private var failedDraftAction: (() -> Void)?
    @Published private(set) var newDraftShortcut: KeyboardShortcutConfiguration
    var translateShortcut: KeyboardShortcutConfiguration { configStore.configuration.translateShortcut }
    @Published private(set) var quickSwitcherShortcut: KeyboardShortcutConfiguration
    var toggleToDoShortcut: KeyboardShortcutConfiguration { configStore.configuration.toggleToDoShortcut }
    var preferredSessionSidebarWidth: CGFloat {
        CGFloat(configStore.configuration.sessionSidebarWidth)
    }
    @Published private(set) var isSessionSidebarCollapsed: Bool

    func persistSessionSidebarCollapsed(_ collapsed: Bool) {
        guard configStore.configuration.isSessionSidebarCollapsed != collapsed else { return }
        configStore.configuration.isSessionSidebarCollapsed = collapsed
        configStore.save()
    }

    func persistSessionSidebarWidth(_ width: CGFloat) {
        let normalized = AppConfiguration.normalizedSessionSidebarWidth(Int(width.rounded()))
        guard configStore.configuration.sessionSidebarWidth != normalized else { return }
        configStore.configuration.sessionSidebarWidth = normalized
        configStore.save()
    }

    @Published var outputText = "" {
        didSet {
            guard selectedSourceDraftID != nil else {
                if !outputText.isEmpty { outputText = "" }
                return
            }
            guard !isApplyingTranslationVersion,
                  translationVersions.indices.contains(selectedTranslationVersionIndex)
            else { return }
            translationVersions[selectedTranslationVersionIndex].text = outputText
        }
    }
    @Published private var draftsShowingTranslation: Set<UUID> = []
    @Published private(set) var translationVersions: [TranslationVersion] = []
    @Published private(set) var translationNotice: String?
    private var alternativeAttempt = 0
    @Published private(set) var selectedTranslationVersionIndex = 0
    @Published private(set) var canRestorePreviousTranslation = false
    @Published private(set) var isPreviousTranslationRestored = false

    var hasDraftContent: Bool {
        selectedSourceDraftID != nil
            && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // Remember the user's choice per draft, while empty drafts always stay source-only.
    var isTranslationVisible: Bool {
        guard let selectedSourceDraftID else { return false }
        return hasDraftContent && draftsShowingTranslation.contains(selectedSourceDraftID)
    }

    var canReopenTranslation: Bool {
        hasDraftContent && !isTranslationVisible && hasTranslationToShow
    }

    var canPerformTranslationCommand: Bool {
        hasDraftContent && (!isLoading || !isTranslationVisible)
    }

    private var hasTranslationToShow: Bool {
        !translationVersions.isEmpty || !outputText.isEmpty || hasActiveTranslationRequest
    }

    @Published private(set) var selectedTargetLanguage: TranslationLanguage

    @Published var isLoading = false
    @Published var isPolishingInput = false
    @Published var errorMessage: String?
    @Published private(set) var canRetryPolish = false
    @Published private(set) var sourceDrafts: [SourceDraft]
    @Published private(set) var sourceSessions: [DraftSession]
    @Published private var showToDosFirst = false
    @Published private(set) var isShowingToDos = false
    @Published private(set) var lastToDoChange: MessageToDoChange?
    @Published private(set) var lastArchivedDraftUndo: ArchivedDraftUndo?
    @Published private(set) var presentedSearch: WorkspaceSearchMode?
    @Published var sessionRenameTarget: SessionRenameTarget?
    @Published private(set) var highlightedDraftID: UUID?
    var feedbackDismissDelay: Duration = .seconds(4)
    private var feedbackAutoDismissTask: Task<Void, Never>?
    private var isFeedbackHoverPaused = false
    private var highlightPulseTask: Task<Void, Never>?
    @Published private(set) var selectedDraftReorderRevision = UUID()
    @Published private(set) var selectedSourceDraftID: UUID?
    @Published private(set) var selectedSourceSessionID: UUID?
    @Published private(set) var isOutputStale = false
    @Published private(set) var copyFeedbackTrigger = 0
    @Published private(set) var draftCopyFeedbackTrigger = 0
    @Published private(set) var polishInputShortcut: KeyboardShortcutConfiguration
    @Published private(set) var polishStatusMessage: String?
    @Published private(set) var polishStatusTone: PolishStatusTone = .information
    @Published private(set) var canUndoAppliedPolish = false
    @Published private(set) var polishReview: PolishReviewSession?
    var polishInProgress: Bool { isPolishingInput || polishReview != nil }
    @Published private var blockedWritingAction: SourceDraftAction?

    @Published private(set) var canUseCloudPolish: Bool
    @Published private(set) var canUseCloudTranslation: Bool
    @Published private(set) var providerStatusMessage: String?
    private var providerRevision: UUID?
    private let configStore: ConfigStore
    private let sourceDraftStore: SourceDraftStore?
    let draftSnapshotStore: DraftSnapshotStore?
    private let polishEngine: any WritingEditing
    private let translationEngine: any TranslationEngine
    private let usageStatisticsStore: UsageStatisticsStore?
    private let clipboardWriter: (String) -> Void
    private var translationTask: Task<Void, Never>?
    private var translationRequestID = UUID()
    private var cachedTranslations: [UUID: CachedTranslation] = [:]
    private var previousTranslations: [UUID: CachedTranslation] = [:]
    private var draftsRestoringPreviousTranslation: Set<UUID> = []
    private var isApplyingTranslationVersion = false
    private var inputPolishTask: Task<Void, Never>?
    private var inputPolishRequestID = UUID()
    private var polishStartedAt: ContinuousClock.Instant?
    private var hasReceivedPolishContent = false
    private var isApplyingPolishedInput = false
    private var isChangingSourceDraft = false
    private var appliedPolishUndo: AppliedPolishUndo?
    private var lastGeneratedInput: String?
    private var lastGeneratedTargetLanguage: TranslationLanguage?
    private var cancellables = Set<AnyCancellable>()

    init(
        configStore: ConfigStore,
        sourceDraftStore: SourceDraftStore? = nil,
        initialDraftCollection: SourceDraftCollection? = nil,
        draftSnapshotStore: DraftSnapshotStore? = nil,
        polishEngine: any WritingEditing,
        translationEngine: any TranslationEngine,
        usageStatisticsStore: UsageStatisticsStore? = nil,
        canUseCloudPolish: Bool = true,
        canUseCloudTranslation: Bool = true,
        clipboardWriter: @escaping (String) -> Void = { text in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    ) {
        self.canUseCloudPolish = canUseCloudPolish
        self.canUseCloudTranslation = canUseCloudTranslation
        self.configStore = configStore
        isSessionSidebarCollapsed = configStore.configuration.isSessionSidebarCollapsed
        self.sourceDraftStore = sourceDraftStore
        self.draftSnapshotStore = draftSnapshotStore
        self.polishEngine = polishEngine
        self.translationEngine = translationEngine
        self.usageStatisticsStore = usageStatisticsStore
        self.clipboardWriter = clipboardWriter
        let collection = sourceDraftStore?.collection ?? initialDraftCollection ?? .default
        sourceDrafts = collection.drafts
        sourceSessions = collection.sessions
        selectedSourceDraftID = collection.selectedDraftID
        selectedSourceSessionID = collection.selectedSessionID
        inputText = collection.selectedDraft?.text ?? ""
        selectedTargetLanguage = configStore.configuration.translationTargetLanguage
        polishInputShortcut = configStore.configuration.polishInputShortcut
        newDraftShortcut = configStore.configuration.newDraftShortcut
        quickSwitcherShortcut = configStore.configuration.quickSwitcherShortcut

        configStore.$configuration.map(\.newDraftShortcut).removeDuplicates().assign(to: &$newDraftShortcut)
        configStore.$configuration.map(\.quickSwitcherShortcut).removeDuplicates().assign(to: &$quickSwitcherShortcut)
        configStore.$configuration.map(\.showToDosFirst).removeDuplicates().assign(to: &$showToDosFirst)

        configStore.$configuration
            .map(\.isSessionSidebarCollapsed)
            .removeDuplicates()
            .sink { [weak self] collapsed in self?.isSessionSidebarCollapsed = collapsed }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.writingPreferences)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.cancelInputPolish() }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.polishVocabulary)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                if self?.isPolishingInput == true { self?.cancelInputPolish() }
            }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.polishInputShortcut)
            .removeDuplicates()
            .sink { [weak self] shortcut in
                self?.polishInputShortcut = shortcut
            }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.translationTargetLanguage)
            .removeDuplicates()
            .sink { [weak self] language in
                guard let self, selectedTargetLanguage != language else { return }
                if hasActiveTranslationRequest {
                    invalidateTranslationRequest()
                }
                selectedTargetLanguage = language
                translationNotice = nil
                updateOutputFreshness()
            }
            .store(in: &cancellables)

        sourceDraftStore?.$archivedMessageCount.assign(to: &$archivedMessageCount)

        sourceDraftStore?.$collection
            .sink { [weak self] collection in
                self?.refreshVisibleSourceDrafts(from: collection)
            }
            .store(in: &cancellables)

        sourceDraftStore?.$lastError
            .sink { [weak self] error in
                self?.draftStorageError = error
                // Any successful save resolves the previous failure, including selection
                // commits and debounced text saves that do not invoke a draft action.
                if error == nil { self?.failedDraftAction = nil }
            }
            .store(in: &cancellables)

    }

    func refreshProviderAccess(canPolish: Bool, canTranslate: Bool, statusMessage: String? = nil,
                              connectionRevision: UUID? = nil) {
        let providerChanged = providerRevision != connectionRevision
        // Already completed results belong to the local draft and remain usable when the provider changes.
        if (providerChanged || (canUseCloudPolish && !canPolish)),
           polishInProgress || inputPolishTask != nil { cancelInputPolish() }
        if providerChanged || (canUseCloudTranslation && !canTranslate) { cancelTranslation() }
        if providerChanged
            || (blockedWritingAction == .polish && canPolish)
            || (blockedWritingAction == .translate && canTranslate) {
            dismissWritingAccessMessage()
        }
        providerRevision = connectionRevision
        canUseCloudPolish = canPolish
        canUseCloudTranslation = canTranslate
        providerStatusMessage = statusMessage
    }

    func stop() {
        feedbackAutoDismissTask?.cancel()
        highlightPulseTask?.cancel()
        draftHistorySearchTask?.cancel()
        cancelInputPolish()
        cancelTranslation()
    }

    @discardableResult
    func copyPlainText(_ text: String, announcement: String = "Message copied") -> Bool {
        guard !text.isEmpty else { return false }
        clipboardWriter(text)
        usageStatisticsStore?.recordCopyAction()
        announceAccessibility(announcement)
        return true
    }

    func copyOutput(recordsUsage: Bool = true) {
        guard selectedSourceDraftID != nil, !outputText.isEmpty else { return }

        clipboardWriter(outputText)
        if recordsUsage {
            usageStatisticsStore?.recordCopyAction()
        }
        copyFeedbackTrigger += 1
        announceAccessibility("Translation copied")
    }

    func copyDraft() {
        guard let selectedSourceDraftID else { return }
        copySourceDraft(selectedSourceDraftID)
    }

    @discardableResult
    func copySourceDraft(_ id: UUID) -> Bool {
        guard let draft = sourceDrafts.first(where: { $0.id == id }) else { return false }
        let text: String
        if id == selectedSourceDraftID {
            guard commitDraftEditing?() != false, selectedSourceDraftID == id else { return false }
            text = inputText
        } else {
            // Copying another message must not commit composition, move focus, or cancel
            // generation in the editor the user is currently working in.
            text = draft.text
        }
        guard !text.isEmpty else { return false }
        clipboardWriter(text)
        usageStatisticsStore?.recordCopyAction()
        if id == selectedSourceDraftID { draftCopyFeedbackTrigger += 1 }
        announceAccessibility("Message copied")
        return true
    }

    @discardableResult
    func prepareSourceDraftAction(_ id: UUID) -> Bool {
        guard sourceDrafts.contains(where: { $0.id == id }) else { return false }
        if selectedSourceDraftID == id {
            return commitDraftEditing?() != false
        }
        return selectSourceDraft(id)
    }

    func isSourceDraftReadyForAction(_ id: UUID) -> Bool {
        selectedSourceDraftID == id
            && sourceDrafts.contains(where: { $0.id == id })
            && (isSourceEditorReady?(id) ?? true)
    }

    @discardableResult
    func performPreparedSourceDraftAction(_ action: SourceDraftAction, draftID: UUID) -> Bool {
        // Selection publishes before SwiftUI attaches its native text editor. Check the
        // target again after composition commits, immediately before starting its request.
        guard isSourceDraftReadyForAction(draftID),
              commitDraftEditing?() != false,
              isSourceDraftReadyForAction(draftID) else { return false }
        switch action {
        case .polish:
            guard !polishInProgress else { return false }
            polishInput()
            return isPolishingInput
        case .translate:
            return performTranslationCommand()
        }
    }

    func reportPreparedActionUnavailable(_ action: SourceDraftAction) {
        guard selectedSourceDraftID != nil else { return }
        switch action {
        case .polish:
            polishStatusMessage = "The message editor is still opening. Try Polish again."
            polishStatusTone = .information
        case .translate:
            errorMessage = "The message editor is still opening. Try Translate again."
        }
    }

    func collapseTranslation() {
        guard let selectedSourceDraftID else { return }
        draftsShowingTranslation.remove(selectedSourceDraftID)
    }

    func showTranslation() {
        guard let selectedSourceDraftID, hasDraftContent else { return }
        if hasTranslationToShow {
            draftsShowingTranslation.insert(selectedSourceDraftID)
        } else {
            translate()
        }
    }

    @discardableResult
    func performTranslationCommand() -> Bool {
        guard canPerformTranslationCommand else { return false }
        if !isTranslationVisible {
            showTranslation()
            return isTranslationVisible
        }
        translate()
        return isLoading
    }

    var canSelectPreviousTranslationVersion: Bool {
        selectedTranslationVersionIndex > 0
    }

    var canSelectNextTranslationVersion: Bool {
        selectedTranslationVersionIndex + 1 < translationVersions.count
    }

    func selectPreviousTranslationVersion() {
        selectTranslationVersion(at: selectedTranslationVersionIndex - 1)
    }

    func selectNextTranslationVersion() {
        selectTranslationVersion(at: selectedTranslationVersionIndex + 1)
    }

    func restorePreviousTranslation() {
        guard let selectedSourceDraftID,
              commitDraftEditing?() != false,
              self.selectedSourceDraftID == selectedSourceDraftID,
              var previous = previousTranslations[selectedSourceDraftID] else { return }
        cancelTranslation()
        let current = currentTranslation
        // Within the same history undo changes the selection. Both sides share the latest hand edits.
        if let id = previous.selectedVersion?.id, let index = current.versions.firstIndex(where: { $0.id == id }) {
            previous.versions = current.versions
            previous.selectedVersionIndex = index
            previous.alternativeAttempt = current.alternativeAttempt
        }
        previousTranslations[selectedSourceDraftID] = current
        applyCachedTranslation(previous)
        isPreviousTranslationRestored.toggle()
        if isPreviousTranslationRestored {
            draftsRestoringPreviousTranslation.insert(selectedSourceDraftID)
        } else {
            draftsRestoringPreviousTranslation.remove(selectedSourceDraftID)
        }
        updateOutputFreshness()
        errorMessage = nil
        announceAccessibility(isPreviousTranslationRestored ? "Regeneration undone" : "Regeneration restored")
    }

    func selectTargetLanguage(_ language: TranslationLanguage, regenerate: Bool = true) {
        guard selectedTargetLanguage != language else { return }
        configStore.configuration.translationTargetLanguage = language
        configStore.save()
        if regenerate, hasDraftContent {
            translate()
        }
    }

    func clearInput() {
        guard let selectedSourceDraftID else { return }
        cancelInputPolish()
        draftSnapshotStore?.record(
            draftID: selectedSourceDraftID,
            text: inputText,
            reason: .beforeClear
        )
        inputText = ""
        if draftSnapshotStore?.lastError != nil {
            polishStatusMessage = "The Source was cleared, but its local recovery snapshot could not be saved."
            polishStatusTone = .warning
        }
    }

    func translate() {
        guard commitSelectedDraftEditing(), let selectedSourceDraftID, hasDraftContent else { return }
        guard checkWritingAccess(for: .translate) else { return }
        if polishInProgress { cancelInputPolish() }
        cancelTranslation()
        draftsShowingTranslation.insert(selectedSourceDraftID)
        let request = TranslationRequest(
            requestID: translationRequestID,
            source: SourceSnapshot(draftID: selectedSourceDraftID, text: inputText),
            targetLanguage: selectedTargetLanguage,
            alternative: translationAlternative
        )
        let copyResult = configStore.configuration.copyGeneratedResultToClipboard
        translationNotice = nil
        errorMessage = nil
        isLoading = true
        translationTask = Task { [weak self] in
            await self?.generateTranslationResult(request: request, copyResultToClipboard: copyResult)
        }
    }

    func cancelTranslationRequest() {
        let wasActive = hasActiveTranslationRequest
        invalidateTranslationRequest()
        if wasActive {
            announceAccessibility("Translation canceled")
        }
    }

    func polishInput() {
        guard !polishInProgress else { return }
        startPolish()
    }

    func updatePolishReview(_ session: PolishReviewSession) {
        guard session.id == polishReview?.id else { return }
        polishReview = session
    }

    func confirmPolishReview(id: UUID, skip: Bool = false) {
        guard let session = polishReview, session.id == id, !isPolishingInput,
              session.review.source.draftID == selectedSourceDraftID,
              session.review.source.text == inputText, checkWritingAccess(for: .polish),
              commitDraftEditing?() != false, polishReview?.id == id else { return }
        let terms = skip ? session.rows.map(\.item.original) : session.rows.map(\.value)
        guard let corrected = try? session.review.applying(terms) else { return }
        if !skip {
            var config = configStore.configuration
            guard let updated = session.additions(to: config.polishVocabulary) else {
                polishReview?.warning = "Vocabulary is full. Uncheck Remember to continue."
                return
            }
            if config.polishVocabulary != updated {
                config.polishVocabulary = updated
                guard configStore.save(config) else {
                    polishReview?.warning = "Couldn’t save this correction. Uncheck Remember to continue."
                    return
                }
            }
        }
        startPolish(corrected: corrected, terms: terms, session: session)
    }

    private func startPolish(corrected: String? = nil, terms: [String] = [], session: PolishReviewSession? = nil) {
        guard let selectedSourceDraftID, !isPolishingInput else { return }
        guard checkWritingAccess(for: .polish) else { return }
        guard session != nil || commitDraftEditing?() != false,
              self.selectedSourceDraftID == selectedSourceDraftID else { return }
        do {
            try PolishConfiguration.validatePreferences(
                configStore.configuration.writingPreferences,
                vocabulary: configStore.configuration.polishVocabulary
            )
        } catch {
            polishStatusMessage = error.localizedDescription
            polishStatusTone = .warning
            return
        }
        let trimmedInput = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return }
        let startedAt = ContinuousClock().now
        cancelInputPolish()
        cancelTranslation()

        let originalInput = inputText

        if session == nil {
            draftSnapshotStore?.record(draftID: selectedSourceDraftID, text: originalInput, reason: .beforePolish)
        }

        let requestID = UUID()
        inputPolishRequestID = requestID
        polishStartedAt = startedAt
        hasReceivedPolishContent = false
        isPolishingInput = true
        errorMessage = nil
        polishStatusMessage = session == nil
            ? "Checking meaning and punctuation… Editing will cancel."
            : "Polishing with your choices… Editing will cancel."
        polishStatusTone = .information

        inputPolishTask = Task { [weak self] in
            await self?.polishInput(originalInput, requestID: requestID, corrected: corrected, terms: terms, session: session)
        }
    }

    // Access feedback belongs to the draft, even before its translation panel opens.
    // Keep it separate from Polish's result, retry, and Undo state.
    var writingAccessMessage: String? {
        guard blockedWritingAction != nil else { return nil }
        return providerStatusMessage
            ?? "Choose a provider in Settings → AI Providers to use Polish and Translate."
    }

    private func checkWritingAccess(for action: SourceDraftAction) -> Bool {
        let hasAccess = switch action {
        case .polish: canUseCloudPolish
        case .translate: canUseCloudTranslation
        }
        guard hasAccess else {
            blockedWritingAction = action
            if let writingAccessMessage { announceAccessibility(writingAccessMessage) }
            return false
        }
        dismissWritingAccessMessage()
        return true
    }

    func dismissWritingAccessMessage() {
        blockedWritingAction = nil
    }

    @discardableResult
    func selectSourceDraft(_ id: UUID) -> Bool {
        guard sourceDrafts.contains(where: { $0.id == id }) else { return false }
        guard selectedSourceDraftID != id else { return true }
        guard commitSelectedDraftEditing() else { return false }
        if let sourceDraftStore {
            sourceDraftStore.updateSelectedDraftText(inputText)
            guard sourceDraftStore.selectDraft(id: id),
                  let draft = sourceDraftStore.selectedDraft, draft.id == id else { return false }
            if selectedSourceDraftID != id { applySelectedDraft(draft) }
        } else if let draft = sourceDrafts.first(where: { $0.id == id }) {
            applySelectedDraft(draft)
        }
        return selectedSourceDraftID == id
    }

    var allMessagesInSelectedSession: [SourceDraft] {
        guard let selectedSourceSessionID else { return [] }
        return sourceDrafts.filter { $0.sessionID == selectedSourceSessionID }
    }

    var messagesInSelectedSession: [SourceDraft] {
        allMessagesInSelectedSession.orderedForSession(toDosFirst: showToDosFirst)
    }

    func reorderableDraftIDs(for draft: SourceDraft) -> [UUID] {
        sourceDrafts.filter { draft.sharesReorderGroup(with: $0, toDosFirst: showToDosFirst) }.map(\.id)
    }

    var toDoCount: Int { sourceDrafts.lazy.filter(\.isToDo).count }

    func toDoMessages(matching query: String) -> [MessageToDoItem] {
        let search = DraftHistorySearch(query: query)
        let draftsBySession = Dictionary(grouping: sourceDrafts, by: \.sessionID)
        let sessionTitles = Dictionary(uniqueKeysWithValues: sourceSessions.enumerated().map { index, session in
            (session.id, session.displayTitle(messages: draftsBySession[session.id] ?? [], fallbackNumber: index + 1))
        })
        return sourceDrafts.compactMap { draft -> MessageToDoItem? in
            guard let markedAt = draft.toDoMarkedAt, let title = sessionTitles[draft.sessionID],
                  search.matches(fields: [draft.text, draft.customTitle ?? "", title]) else { return nil }
            return MessageToDoItem(draft: draft, sessionTitle: title, markedAt: markedAt)
        }.sorted {
            if $0.markedAt == $1.markedAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.markedAt > $1.markedAt
        }
    }

    func showToDos() {
        guard !isShowingToDos, commitSelectedDraftEditing() else { return }
        isShowingToDos = true
    }

    func hideToDos() {
        guard isShowingToDos else { return }
        isShowingToDos = false
    }

    func toggleToDos() {
        if isShowingToDos {
            hideToDos()
        } else {
            showToDos()
        }
    }

    func presentSearch(_ mode: WorkspaceSearchMode?) {
        guard mode != presentedSearch else { return }
        if presentedSearch == nil, !commitSelectedDraftEditing() { return }
        presentedSearch = mode
    }

    func toggleQuickSwitcher() {
        presentSearch(presentedSearch == .quickSwitcher ? nil : .quickSwitcher)
    }

    func toggleSelectedDraftToDo() {
        guard let id = selectedSourceDraftID,
              let draft = sourceDrafts.first(where: { $0.id == id }) else { return }
        setMessageToDo(id, isToDo: !draft.isToDo)
    }

    func pulseHighlightedDraft(_ id: UUID) {
        highlightPulseTask?.cancel()
        highlightedDraftID = id
        highlightPulseTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard !Task.isCancelled, self?.highlightedDraftID == id else { return }
            self?.highlightedDraftID = nil
        }
    }

    func quickSwitchItems(matching query: String) -> [QuickSwitchItem] {
        let search = DraftHistorySearch(query: query)
        let draftsBySession = Dictionary(grouping: sourceDrafts, by: \.sessionID)
        let sessionTitles = Dictionary(uniqueKeysWithValues: sourceSessions.enumerated().map { index, session in
            (session.id, session.displayTitle(messages: draftsBySession[session.id] ?? [], fallbackNumber: index + 1))
        })

        let sessionItems = sourceSessions.compactMap { session -> QuickSwitchItem? in
            let title = sessionTitles[session.id] ?? "Session"
            let count = draftsBySession[session.id]?.count ?? 0
            guard search.matches(fields: [title]) else { return nil }
            return QuickSwitchItem(
                id: "session-\(session.id.uuidString)",
                kind: .session(session.id),
                title: title,
                subtitle: "\(count) message\(count == 1 ? "" : "s")\(session.isPinned ? " · Pinned" : "")",
                systemImage: session.isPinned ? "pin.fill" : "folder",
                isToDo: false
            )
        }

        let toDoItems = toDoMessages(matching: query).map { item in
            QuickSwitchItem(
                id: "todo-\(item.id.uuidString)",
                kind: .toDo(item.id),
                title: item.draft.messagePreview,
                subtitle: "To Do · \(item.sessionTitle)",
                systemImage: "flag.fill",
                isToDo: true
            )
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftItems: [QuickSwitchItem] = sourceDrafts.compactMap { draft in
            guard !draft.isToDo else { return nil }
            if trimmed.isEmpty && draft.isEmptyDraft { return nil }
            let sessionTitle = sessionTitles[draft.sessionID] ?? "Session"
            guard search.matches(fields: [draft.text, draft.customTitle ?? "", sessionTitle]) else { return nil }
            return QuickSwitchItem(
                id: "draft-\(draft.id.uuidString)",
                kind: .draft(draft.id),
                title: draft.messagePreview,
                subtitle: sessionTitle,
                systemImage: "doc.text",
                isToDo: false
            )
        }

        if trimmed.isEmpty {
            return Array((toDoItems + sessionItems + draftItems.prefix(8)).prefix(24))
        }
        return Array((sessionItems + toDoItems + draftItems).prefix(30))
    }

    @discardableResult
    func openQuickSwitchItem(_ item: QuickSwitchItem) -> UUID? {
        switch item.kind {
        case .session(let sessionID):
            selectSourceSession(sessionID)
            guard selectedSourceSessionID == sessionID else { return nil }
            presentedSearch = nil
            return nil
        case .toDo(let draftID), .draft(let draftID):
            guard selectSourceDraft(draftID) else { return nil }
            if isShowingToDos { isShowingToDos = false }
            presentedSearch = nil
            pulseHighlightedDraft(draftID)
            return draftID
        }
    }

    @discardableResult
    func openToDoMessage(_ id: UUID) -> Bool {
        guard sourceDrafts.contains(where: { $0.id == id && $0.isToDo }), selectSourceDraft(id) else { return false }
        isShowingToDos = false
        pulseHighlightedDraft(id)
        return true
    }

    @discardableResult
    func setMessageToDo(_ id: UUID, isToDo: Bool) -> Bool {
        guard let draft = sourceDrafts.first(where: { $0.id == id }), isToDo != draft.isToDo else { return false }
        let change = MessageToDoChange(draftID: id, previous: draft.toDoMarkedAt,
                                       current: isToDo ? Date().timeIntervalSince1970 : nil)
        return saveToDoChange(change, undoing: false)
    }

    func undoToDoChange() {
        guard let lastToDoChange else { return }
        saveToDoChange(lastToDoChange, undoing: true)
    }

    func dismissToDoFeedback() {
        feedbackAutoDismissTask?.cancel()
        lastToDoChange = nil
    }

    func dismissArchiveFeedback() {
        feedbackAutoDismissTask?.cancel()
        lastArchivedDraftUndo = nil
    }

    func dismissWorkspaceFeedback() {
        feedbackAutoDismissTask?.cancel()
        lastToDoChange = nil
        lastArchivedDraftUndo = nil
    }

    func setFeedbackHoverPaused(_ paused: Bool) {
        guard isFeedbackHoverPaused != paused else { return }
        isFeedbackHoverPaused = paused
        if paused {
            feedbackAutoDismissTask?.cancel()
        } else if lastToDoChange != nil || lastArchivedDraftUndo != nil {
            scheduleFeedbackAutoDismiss()
        }
    }

    private func scheduleFeedbackAutoDismiss() {
        feedbackAutoDismissTask?.cancel()
        guard !isFeedbackHoverPaused else { return }
        let delay = feedbackDismissDelay
        feedbackAutoDismissTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, !self.isFeedbackHoverPaused else { return }
            self.lastToDoChange = nil
            self.lastArchivedDraftUndo = nil
        }
    }

    @discardableResult
    private func saveToDoChange(_ change: MessageToDoChange, undoing: Bool) -> Bool {
        guard let index = sourceDrafts.firstIndex(where: { $0.id == change.draftID }),
              sourceDrafts[index].toDoMarkedAt == (undoing ? change.current : change.previous) else { return false }
        let timestamp = undoing ? change.previous : change.current
        if let sourceDraftStore {
            guard sourceDraftStore.setToDoMarkedAt(timestamp, for: change.draftID) else {
                failedDraftAction = { [weak self] in _ = self?.saveToDoChange(change, undoing: undoing) }
                return false
            }
        } else {
            sourceDrafts[index].toDoMarkedAt = timestamp
        }
        lastArchivedDraftUndo = nil
        lastToDoChange = undoing ? nil : change
        if lastToDoChange != nil {
            scheduleFeedbackAutoDismiss()
        } else {
            feedbackAutoDismissTask?.cancel()
        }
        failedDraftAction = nil
        return true
    }

    func sessionTitle(_ sessionID: UUID) -> String {
        guard let index = sourceSessions.firstIndex(where: { $0.id == sessionID }) else {
            return "Session"
        }
        return sourceSessions[index].displayTitle(
            messages: sourceDrafts.filter { $0.sessionID == sessionID },
            fallbackNumber: index + 1
        )
    }

    func selectSourceSession(_ id: UUID) {
        guard sourceSessions.contains(where: { $0.id == id }) else { return }
        guard selectedSourceSessionID != id else {
            if isShowingToDos { isShowingToDos = false }
            return
        }
        guard commitSelectedDraftEditing() else { return }
        if let sourceDraftStore {
            sourceDraftStore.updateSelectedDraftText(inputText)
            guard sourceDraftStore.selectSession(id: id),
                  sourceDraftStore.collection.selectedSessionID == id else { return }
            refreshVisibleSourceDrafts(from: sourceDraftStore.collection)
        } else {
            var collection = SourceDraftCollection(
                selectedDraftID: selectedSourceDraftID,
                drafts: sourceDrafts,
                sessions: sourceSessions,
                selectedSessionID: selectedSourceSessionID
            )
            collection.selectSession(id: id)
            refreshVisibleSourceDrafts(from: collection)
        }
        if isShowingToDos { isShowingToDos = false }
    }

    func selectNextSourceDraft() {
        selectSourceDraft(offsetFromSelectionBy: 1)
    }

    func selectPreviousSourceDraft() {
        selectSourceDraft(offsetFromSelectionBy: -1)
    }

    func renameSourceSession(_ id: UUID, customTitle: String?) {
        guard sourceSessions.contains(where: { $0.id == id }), let sourceDraftStore else { return }
        if sourceDraftStore.renameSession(id: id, customTitle: customTitle) {
            failedDraftAction = nil
        } else {
            failedDraftAction = { [weak self] in
                self?.renameSourceSession(id, customTitle: customTitle)
            }
        }
    }

    func setSourceSessionPinned(_ id: UUID, isPinned: Bool) {
        guard sourceSessions.contains(where: { $0.id == id }), let sourceDraftStore else { return }
        if sourceDraftStore.setSessionPinned(id: id, isPinned: isPinned) {
            failedDraftAction = nil
        } else {
            failedDraftAction = { [weak self] in
                self?.setSourceSessionPinned(id, isPinned: isPinned)
            }
        }
    }

    private func applySelectedDraft(_ draft: SourceDraft) {
        dismissWritingAccessMessage()
        cacheCurrentTranslation()
        cancelTranslation()
        cancelInputPolish()
        selectedSourceDraftID = draft.id
        selectedSourceSessionID = draft.sessionID
        canRestorePreviousTranslation = previousTranslations[draft.id] != nil
        isPreviousTranslationRestored = draftsRestoringPreviousTranslation.contains(draft.id)
        let cached = cachedTranslations[draft.id]
        applyCachedTranslation(cached)
        isOutputStale = false
        errorMessage = nil
        isLoading = false
        isChangingSourceDraft = true
        inputText = draft.text
        isChangingSourceDraft = false
    }

    private func selectSourceDraft(offsetFromSelectionBy offset: Int) {
        let messages = messagesInSelectedSession
        guard !messages.isEmpty else { return }
        guard let selectedIndex = messages.firstIndex(where: { $0.id == selectedSourceDraftID }) else {
            selectSourceDraft(offset < 0 ? messages[messages.count - 1].id : messages[0].id)
            return
        }
        let normalizedOffset = offset % messages.count
        let targetIndex = (selectedIndex + normalizedOffset + messages.count) % messages.count
        selectSourceDraft(messages[targetIndex].id)
    }

    private func refreshVisibleSourceDrafts(from collection: SourceDraftCollection) {
        sourceDrafts = collection.drafts
        sourceSessions = collection.sessions
        selectedSourceSessionID = collection.selectedSessionID
        let activeDraftIDs = Set(collection.drafts.map(\.id))
        let activeSessionIDs = Set(collection.sessions.map(\.id))
        if let change = lastToDoChange, !activeDraftIDs.contains(change.draftID) { lastToDoChange = nil }
        if let undo = lastArchivedDraftUndo, !activeSessionIDs.contains(undo.restoredDraft.sessionID) {
            lastArchivedDraftUndo = nil
        }
        if let target = sessionRenameTarget, !activeSessionIDs.contains(target.sessionID) {
            sessionRenameTarget = nil
        }
        cachedTranslations = cachedTranslations.filter { activeDraftIDs.contains($0.key) }
        previousTranslations = previousTranslations.filter { activeDraftIDs.contains($0.key) }
        draftsRestoringPreviousTranslation.formIntersection(activeDraftIDs)
        draftsShowingTranslation.formIntersection(activeDraftIDs)
        if let draft = collection.selectedDraft {
            if selectedSourceDraftID != draft.id { applySelectedDraft(draft) }
        } else {
            clearSelectedDraft()
        }
    }

    private func clearSelectedDraft() {
        dismissWritingAccessMessage()
        cacheCurrentTranslation()
        cancelTranslation()
        cancelInputPolish()
        selectedSourceDraftID = nil
        isChangingSourceDraft = true
        inputText = ""
        isChangingSourceDraft = false
        translationVersions = []
        translationNotice = nil
        alternativeAttempt = 0
        selectedTranslationVersionIndex = 0
        canRestorePreviousTranslation = false
        isPreviousTranslationRestored = false
        setOutputText("")
        lastGeneratedInput = nil
        lastGeneratedTargetLanguage = nil
        isOutputStale = false
        errorMessage = nil
        // The next explicit message creation installs fresh native editor hooks.
        commitDraftEditing = nil
        isSourceEditorReady = nil
        applyPolishedText = nil
        undoPolishedText = nil
    }

    private func commitSelectedDraftEditing() -> Bool {
        guard let draftID = selectedSourceDraftID else { return true }
        return commitDraftEditing?() != false && selectedSourceDraftID == draftID
    }

    var canCreateSourceDraft: Bool {
        guard selectedSourceSessionID != nil else { return true }
        return allMessagesInSelectedSession.count < SourceDraftCollection.maximumMessageCountPerSession
    }

    func createSourceDraft() {
        guard canCreateSourceDraft, commitSelectedDraftEditing(), let sourceDraftStore else { return }
        sourceDraftStore.updateSelectedDraftText(inputText)
        let sessionCount = sourceDraftStore.collection.sessions.count
        if sourceDraftStore.createDraft() {
            if isShowingToDos { isShowingToDos = false }
            if sourceDraftStore.collection.sessions.count > sessionCount {
                usageStatisticsStore?.recordSessionCreated()
            }
            usageStatisticsStore?.recordMessageCreated()
            failedDraftAction = nil
        } else {
            failedDraftAction = { [weak self] in self?.createSourceDraft() }
        }
    }

    @discardableResult
    func createSourceSession(customTitle: String? = nil) -> Bool {
        let normalizedTitle = DraftSession.normalizedCustomTitle(customTitle)
        guard customTitle == nil || normalizedTitle != nil,
              commitSelectedDraftEditing(),
              let sourceDraftStore else { return false }
        sourceDraftStore.updateSelectedDraftText(inputText)
        if sourceDraftStore.createSession(customTitle: normalizedTitle) {
            if isShowingToDos { isShowingToDos = false }
            usageStatisticsStore?.recordSessionCreated()
            usageStatisticsStore?.recordMessageCreated()
            failedDraftAction = nil
            return true
        } else {
            failedDraftAction = { [weak self] in self?.createSourceSession(customTitle: normalizedTitle) }
            return false
        }
    }

    @discardableResult
    func moveSourceDraft(_ id: UUID, before targetID: UUID?) -> Bool {
        moveSourceDraft(id, before: targetID, toDosFirst: showToDosFirst)
    }

    @discardableResult
    private func moveSourceDraft(_ id: UUID, before targetID: UUID?, toDosFirst: Bool) -> Bool {
        let messages = allMessagesInSelectedSession
        guard let source = messages.first(where: { $0.id == id }), id != targetID else { return false }
        if let targetID {
            guard let target = messages.first(where: { $0.id == targetID }),
                  source.sharesReorderGroup(with: target, toDosFirst: toDosFirst) else { return false }
        }
        guard commitSelectedDraftEditing(), let sourceDraftStore else { return false }
        sourceDraftStore.updateSelectedDraftText(inputText)
        if sourceDraftStore.moveDraft(id: id, before: targetID, toDosFirst: toDosFirst) {
            failedDraftAction = nil
            if id == selectedSourceDraftID { selectedDraftReorderRevision = UUID() }
            return true
        }
        if sourceDraftStore.lastError != nil {
            failedDraftAction = { [weak self] in self?.moveSourceDraft(id, before: targetID, toDosFirst: toDosFirst) }
        }
        return false
    }

    func canArchiveSourceDraft(_ id: UUID) -> Bool {
        sourceDrafts.contains { $0.id == id }
    }

    func canArchiveSourceSession(_ id: UUID) -> Bool {
        sourceSessions.contains { $0.id == id }
    }

    @discardableResult
    func createInlineSession() -> UUID? {
        guard createSourceSession(customTitle: nil),
              let sessionID = selectedSourceSessionID else { return nil }
        sessionRenameTarget = .sidebar(sessionID)
        return sessionID
    }

    @discardableResult
    func createDraftFromSavedText(_ text: String) -> UUID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, canCreateSourceDraft, commitSelectedDraftEditing(),
              let sourceDraftStore else { return nil }
        sourceDraftStore.updateSelectedDraftText(inputText)
        let sessionCount = sourceDraftStore.collection.sessions.count
        guard sourceDraftStore.createDraft(text: text),
              let newID = sourceDraftStore.selectedDraftID else {
            failedDraftAction = { [weak self] in _ = self?.createDraftFromSavedText(text) }
            return nil
        }
        if isShowingToDos { isShowingToDos = false }
        if sourceDraftStore.collection.sessions.count > sessionCount {
            usageStatisticsStore?.recordSessionCreated()
        }
        usageStatisticsStore?.recordMessageCreated()
        failedDraftAction = nil
        pulseHighlightedDraft(newID)
        if presentedSearch == .archiveHistory { presentedSearch = nil }
        return newID
    }

    func archiveSourceDraft(_ id: UUID) {
        guard sourceDrafts.contains(where: { $0.id == id }),
              let sourceDraftStore else { return }
        let wasSelected = id == selectedSourceDraftID
        if wasSelected {
            guard commitDraftEditing?() != false else { return }
            sourceDraftStore.updateSelectedDraftText(inputText)
            cancelTranslation()
            cancelInputPolish()
        }
        let targetDraft = sourceDraftStore.drafts.first(where: { $0.id == id })
        let siblingIDs = targetDraft.map { draft in
            sourceDraftStore.collection.drafts(inSession: draft.sessionID).map(\.id)
        } ?? []
        let beforeID = siblingIDs.firstIndex(of: id).flatMap { index in
            index + 1 < siblingIDs.count ? siblingIDs[index + 1] : nil
        }
        let archivedMessageHasContent = targetDraft?.hasContent == true
        if sourceDraftStore.archiveDraft(id: id, toDosFirst: showToDosFirst) {
            if archivedMessageHasContent {
                usageStatisticsStore?.recordMessageArchived()
            }
            cachedTranslations.removeValue(forKey: id)
            previousTranslations.removeValue(forKey: id)
            draftsRestoringPreviousTranslation.remove(id)
            draftsShowingTranslation.remove(id)
            reloadDraftHistory()
            if let targetDraft {
                let restored = SourceDraft(
                    id: UUID(),
                    sessionID: targetDraft.sessionID,
                    text: targetDraft.text,
                    createdAt: targetDraft.createdAt,
                    updatedAt: targetDraft.updatedAt,
                    customTitle: targetDraft.customTitle,
                    pinnedAt: targetDraft.pinnedAt,
                    toDoMarkedAt: targetDraft.toDoMarkedAt
                )
                lastToDoChange = nil
                lastArchivedDraftUndo = ArchivedDraftUndo(
                    restoredDraft: restored,
                    beforeDraftID: beforeID,
                    wasSelected: wasSelected
                )
                scheduleFeedbackAutoDismiss()
            }
            failedDraftAction = nil
        } else if sourceDraftStore.lastError != nil {
            failedDraftAction = { [weak self] in self?.archiveSourceDraft(id) }
        }
    }

    @discardableResult
    func undoArchiveDraft() -> UUID? {
        guard let undo = lastArchivedDraftUndo else { return nil }
        return restoreArchivedDraft(undo)
    }

    private func restoreArchivedDraft(_ undo: ArchivedDraftUndo) -> UUID? {
        guard let sourceDraftStore else { return nil }
        if undo.wasSelected {
            guard commitSelectedDraftEditing() else { return nil }
            sourceDraftStore.updateSelectedDraftText(inputText)
        }
        guard sourceDraftStore.insertRestoredDraft(
            undo.restoredDraft,
            before: undo.beforeDraftID,
            select: undo.wasSelected
        ) else {
            if sourceDraftStore.lastError != nil {
                failedDraftAction = { [weak self] in _ = self?.restoreArchivedDraft(undo) }
            }
            return nil
        }
        feedbackAutoDismissTask?.cancel()
        lastArchivedDraftUndo = nil
        failedDraftAction = nil
        guard undo.wasSelected else { return nil }
        pulseHighlightedDraft(undo.restoredDraft.id)
        return undo.restoredDraft.id
    }

    func archiveSourceSession(_ id: UUID) {
        guard sourceSessions.contains(where: { $0.id == id }), let sourceDraftStore else { return }
        let messageIDs = Set(sourceDrafts.filter { $0.sessionID == id }.map(\.id))
        if id == selectedSourceSessionID {
            guard commitSelectedDraftEditing() else { return }
            sourceDraftStore.updateSelectedDraftText(inputText)
            cancelTranslation()
            cancelInputPolish()
        }
        let archivedMessageCount = sourceDraftStore.drafts
            .filter { $0.sessionID == id && $0.hasContent }
            .count
        if sourceDraftStore.archiveSession(id: id) {
            usageStatisticsStore?.recordSessionArchived()
            usageStatisticsStore?.recordMessageArchived(count: archivedMessageCount)
            for messageID in messageIDs {
                cachedTranslations.removeValue(forKey: messageID)
                previousTranslations.removeValue(forKey: messageID)
                draftsRestoringPreviousTranslation.remove(messageID)
                draftsShowingTranslation.remove(messageID)
            }
            reloadDraftHistory()
            failedDraftAction = nil
        } else if sourceDraftStore.lastError != nil {
            failedDraftAction = { [weak self] in self?.archiveSourceSession(id) }
        }
    }

    func retryDraftSave() {
        if let failedDraftAction { failedDraftAction() }
        else { sourceDraftStore?.save() }
    }

    func reloadDraftHistory(debounce: Bool = false) {
        draftHistorySearchTask?.cancel()
        isSearchingDraftHistory = false
        draftHistory = []
        hasMoreDraftHistory = false
        draftHistoryError = nil
        loadMoreDraftHistory(debounce: debounce)
    }

    func loadMoreDraftHistory(debounce: Bool = false) {
        guard !isSearchingDraftHistory else { return }
        let pageSize = 50
        if isFilteringDraftHistory {
            isSearchingDraftHistory = true
            draftHistoryError = nil
            let query = draftHistoryQuery
            let offset = draftHistory.count
            draftHistorySearchTask = Task { [weak self] in
                guard let self else { return }
                do {
                    if debounce { try await Task.sleep(for: .milliseconds(180)) }
                    let page = try await sourceDraftStore?.searchHistory(
                        query: query, limit: pageSize + 1, offset: offset
                    ) ?? []
                    try Task.checkCancellation()
                    draftHistory.append(contentsOf: page.prefix(pageSize))
                    hasMoreDraftHistory = page.count > pageSize
                    isSearchingDraftHistory = false
                } catch {
                    guard !Task.isCancelled else { return }
                    draftHistoryError = error.localizedDescription
                    isSearchingDraftHistory = false
                }
            }
            return
        }
        do {
            let page = try sourceDraftStore?.loadHistory(limit: pageSize + 1, offset: draftHistory.count) ?? []
            draftHistory.append(contentsOf: page.prefix(pageSize))
            hasMoreDraftHistory = page.count > pageSize
            draftHistoryError = nil
        } catch {
            draftHistoryError = error.localizedDescription
        }
    }


    private func cancelInputPolishIfNeededForUserEdit() {
        guard !isApplyingPolishedInput else { return }
        if polishInProgress {
            cancelInputPolish(statusMessage: "Source changed. Polish again.")
        } else if polishStatusMessage != nil {
            dismissPolishStatus()
        }
    }

    func cancelPolish() {
        guard selectedSourceDraftID != nil else { return }
        cancelInputPolish(statusMessage: "Canceled. Your original is unchanged.")
    }

    private func cancelInputPolish(statusMessage: String? = nil) {
        polishReview = nil
        invalidateAppliedPolishUndo()
        inputPolishTask?.cancel()
        inputPolishTask = nil
        inputPolishRequestID = UUID()
        polishStartedAt = nil
        hasReceivedPolishContent = false
        isPolishingInput = false
        canRetryPolish = false
        polishStatusMessage = statusMessage
        polishStatusTone = .information
    }

    private func applyCompletedPolish(_ result: PolishResult, originalText: String, draftID: UUID) {
        guard selectedSourceDraftID == draftID,
              inputText == originalText,
              result.requestID == inputPolishRequestID else { return }
        guard result.polishedText != originalText else {
            polishStatusMessage = "No changes needed."
            polishStatusTone = .success
            return
        }

        isApplyingPolishedInput = true
        let applied: Bool
        if let applyPolishedText {
            applied = applyPolishedText(draftID, originalText, result.polishedText)
        } else {
            inputText = result.polishedText
            applied = true
        }
        isApplyingPolishedInput = false
        guard applied else {
            polishStatusMessage = "Source is still being edited. Polish again when ready."
            polishStatusTone = .information
            canRetryPolish = true
            return
        }

        // Application records a delivered result, not endorsement; Undo keeps this event.
        usageStatisticsStore?.recordPolishApplication(originalText: originalText, appliedText: result.polishedText)
        // Retain recovery snapshots without adding a positive learning example or explicit acceptance.
        draftSnapshotStore?.record(
            draftID: draftID,
            text: result.polishedText,
            reason: .afterPolishApply
        )
        beginAppliedPolishUndo(AppliedPolishUndo(
            draftID: draftID,
            originalText: originalText,
            polishedText: result.polishedText
        ))
        let warning = PolishResultValidator.reviewWarning(original: originalText, polished: result.polishedText)
        let persistenceFailed = draftSnapshotStore?.lastError != nil
        polishStatusMessage = persistenceFailed
            ? "Polished, but its local recovery snapshot could not be saved."
            : warning.map { "Polished. " + $0 } ?? "Polished."
        polishStatusTone = persistenceFailed || warning != nil ? .warning : .success
        announceAccessibility("Polished. Undo is available.")
    }

    func undoAppliedPolish() {
        guard let undo = appliedPolishUndo,
              selectedSourceDraftID == undo.draftID,
              inputText == undo.polishedText else {
            invalidateAppliedPolishUndo()
            return
        }

        isApplyingPolishedInput = true
        let restored: Bool
        if let undoPolishedText {
            restored = undoPolishedText(undo.draftID, undo.polishedText, undo.originalText)
        } else {
            inputText = undo.originalText
            restored = true
        }
        isApplyingPolishedInput = false
        guard restored else { return }

        invalidateAppliedPolishUndo()
        cancelTranslation()
        draftSnapshotStore?.record(
            draftID: undo.draftID,
            text: undo.originalText,
            reason: .afterPolishUndo
        )
        let persistenceFailed = draftSnapshotStore?.lastError != nil
        polishStatusMessage = persistenceFailed
            ? "Polish was undone, but its recovery snapshot could not be saved."
            : "Polish undone."
        polishStatusTone = persistenceFailed ? .warning : .success
    }

    private func captureLargeReplacementSnapshotIfNeeded(
        previousText: String,
        currentText: String
    ) {
        guard let selectedSourceDraftID,
              !isApplyingPolishedInput,
              !isChangingSourceDraft,
              previousText.count >= 80 else {
            return
        }
        let sharedPrefixCount = zip(previousText, currentText)
            .prefix { pair in pair.0 == pair.1 }
            .count
        let retainedRatio = Double(sharedPrefixCount) / Double(max(previousText.count, 1))
        guard currentText.isEmpty || retainedRatio < 0.4 else { return }
        draftSnapshotStore?.record(
            draftID: selectedSourceDraftID,
            text: previousText,
            reason: .beforeLargeReplacement
        )
    }

    private func beginAppliedPolishUndo(_ undo: AppliedPolishUndo) {
        invalidateAppliedPolishUndo()
        appliedPolishUndo = undo
        canUndoAppliedPolish = true
    }

    private func invalidateAppliedPolishUndo() {
        appliedPolishUndo = nil
        canUndoAppliedPolish = false
    }

    func dismissPolishStatus() {
        invalidateAppliedPolishUndo()
        polishStatusMessage = nil
        polishStatusTone = .information
    }

    private func generateTranslationResult(
        request: TranslationRequest,
        copyResultToClipboard: Bool
    ) async {
        defer {
            if translationRequestID == request.requestID {
                translationTask = nil
                isLoading = false
            }
        }
        do {
            let result = try await translationEngine.translate(request)

            guard !Task.isCancelled,
                  result.requestID == request.requestID,
                  translationRequestID == request.requestID,
                  selectedSourceDraftID == request.source.draftID,
                  inputText == request.source.text,
                  selectedTargetLanguage == request.targetLanguage else { return }

            guard let text = result.candidates.first?.text, !text.isEmpty else {
                throw PolishGenerationError.invalidStream
            }
            let previous = currentTranslation
            if request.alternative != nil {
                alternativeAttempt += 1
                let wording = TranslationVersion.comparisonText(text)
                if translationVersions.contains(where: { $0.comparisonText == wording }) {
                    let notice = "The model returned wording already in your history."
                    translationNotice = notice
                    announceAccessibility(notice)
                    return
                }
            } else {
                translationVersions = []
                alternativeAttempt = 0
            }
            if !previous.versions.isEmpty {
                previousTranslations[request.source.draftID] = previous
            }
            canRestorePreviousTranslation = previousTranslations[request.source.draftID] != nil
            draftsRestoringPreviousTranslation.remove(request.source.draftID)
            isPreviousTranslationRestored = false
            translationVersions.append(TranslationVersion(text: text))
            selectedTranslationVersionIndex = translationVersions.count - 1
            setOutputText(text)
            usageStatisticsStore?.recordTranslationCompletion(text: outputText)
            lastGeneratedInput = request.source.text
            lastGeneratedTargetLanguage = request.targetLanguage
            updateOutputFreshness()
            errorMessage = nil

            if copyResultToClipboard, !isOutputStale {
                copyOutput(recordsUsage: false)
            } else {
                announceAccessibility("Translation complete")
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled,
                  translationRequestID == request.requestID,
                  selectedSourceDraftID == request.source.draftID,
                  inputText == request.source.text,
                  selectedTargetLanguage == request.targetLanguage else { return }
            errorMessage = error.localizedDescription
            announceAccessibility("Translation failed")
        }
    }

    private func cancelTranslation() {
        translationTask?.cancel()
        translationTask = nil
        translationRequestID = UUID()
        isLoading = false
    }

    private func invalidateTranslationRequest() {
        cancelTranslation()
        errorMessage = nil
    }

    private func announceAccessibility(_ announcement: String) {
        guard let application = NSApp else { return }
        NSAccessibility.post(
            element: application,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    private var selectedTranslationVersion: TranslationVersion? {
        guard translationVersions.indices.contains(selectedTranslationVersionIndex) else { return nil }
        return translationVersions[selectedTranslationVersionIndex]
    }

    private var translationAlternative: TranslationAlternative? {
        guard lastGeneratedInput == inputText, lastGeneratedTargetLanguage == selectedTargetLanguage,
              let original = selectedTranslationVersion?.generatedText else { return nil }
        return TranslationAlternative(previousTranslation: original, attempt: alternativeAttempt)
    }

    private var hasActiveTranslationRequest: Bool {
        isLoading || translationTask != nil
    }

    private func cacheCurrentTranslation() {
        guard let selectedSourceDraftID,
              sourceDrafts.contains(where: { $0.id == selectedSourceDraftID }) else { return }
        cachedTranslations[selectedSourceDraftID] = currentTranslation
    }

    private var currentTranslation: CachedTranslation {
        let versions = translationVersions.isEmpty && !outputText.isEmpty
            ? [TranslationVersion(text: outputText, isGenerated: false)]
            : translationVersions
        return CachedTranslation(
            versions: versions,
            selectedVersionIndex: selectedTranslationVersionIndex,
            input: lastGeneratedInput,
            alternativeAttempt: alternativeAttempt,
            targetLanguage: lastGeneratedTargetLanguage
        )
    }

    private func applyCachedTranslation(_ cached: CachedTranslation?) {
        translationVersions = cached?.versions ?? []
        selectedTranslationVersionIndex = min(
            cached?.selectedVersionIndex ?? 0,
            max(translationVersions.count - 1, 0)
        )
        translationNotice = nil
        alternativeAttempt = cached?.alternativeAttempt ?? 0
        setOutputText(cached?.selectedVersion?.text ?? "")
        lastGeneratedInput = cached?.input
        lastGeneratedTargetLanguage = cached?.targetLanguage
    }

    private func updateOutputFreshness() {
        guard !outputText.isEmpty else {
            isOutputStale = false
            return
        }

        isOutputStale = inputText != lastGeneratedInput
            || selectedTargetLanguage != lastGeneratedTargetLanguage
    }

    private func selectTranslationVersion(at index: Int) {
        guard !isLoading, commitSelectedDraftEditing(), translationVersions.indices.contains(index),
              index != selectedTranslationVersionIndex else { return }
        selectedTranslationVersionIndex = index
        let candidate = translationVersions[index]
        setOutputText(candidate.text)
        translationNotice = nil
        errorMessage = nil
        updateOutputFreshness()
        announceAccessibility("Translation \(index + 1) of \(translationVersions.count)")
    }

    private func setOutputText(_ text: String) {
        isApplyingTranslationVersion = true
        outputText = text
        isApplyingTranslationVersion = false
    }

    private func polishInput(_ originalInput: String, requestID: UUID, corrected: String?,
                             terms: [String], session: PolishReviewSession?) async {
        // A canceled task may start after the user has already left this draft.
        guard let selectedSourceDraftID, !Task.isCancelled,
              inputPolishRequestID == requestID, inputText == originalInput else { return }
        isPolishingInput = true
        errorMessage = nil
        defer {
            if inputPolishRequestID == requestID {
                if let startedAt = polishStartedAt {
                    Self.logPolishPhase("click_to_ready", startedAt: startedAt, succeeded: !canRetryPolish && !Task.isCancelled)
                }
                polishStartedAt = nil
                isPolishingInput = false
                inputPolishTask = nil
            }
        }

        do {
            let sourceText = corrected ?? originalInput
            let source = SourceSnapshot(draftID: selectedSourceDraftID, text: sourceText)
            let vocabulary = configStore.configuration.polishVocabulary
            let context: PolishContext
            if let session {
                context = PolishContext(styleExamples: session.review.styleExamples)
            } else if let sourceDraftStore {
                context = await sourceDraftStore.polishContext(for: source,
                    snapshots: draftSnapshotStore?.loadSnapshots() ?? [], vocabulary: vocabulary)
            } else {
                context = PolishContext()
            }
            guard !Task.isCancelled, inputPolishRequestID == requestID, inputText == originalInput else { return }
            let writingRequest = WritingEditRequest(
                requestID: requestID,
                source: source,
                intent: .refine,
                writingPreferences: configStore.configuration.writingPreferences,
                customVocabulary: PolishReview.relevantVocabulary(vocabulary, in: sourceText),
                reviewedTerms: terms,
                polishContext: context
            )
            let modelStart = ContinuousClock().now
            let result: PolishResult
            let review: PolishReview?
            do {
                let writingResult = try await polishEngine.edit(writingRequest) { [weak self] text in
                    await MainActor.run { [weak self] in
                        guard let self, self.inputPolishRequestID == requestID,
                              self.inputText == originalInput, self.isPolishingInput else { return }
                        if !text.isEmpty, !self.hasReceivedPolishContent, let startedAt = self.polishStartedAt {
                            self.hasReceivedPolishContent = true
                            self.polishStatusMessage = "Polishing… Editing will cancel."
                            Self.logPolishPhase("first_text", startedAt: startedAt, succeeded: true)
                        }
                    }
                }
                review = writingResult.review
                result = try PolishResultValidator.validate(
                    PolishResult(requestID: writingResult.requestID, polishedText: writingResult.text),
                    for: writingRequest.polishRequest
                )
                Self.logPolishPhase("model", startedAt: modelStart, succeeded: true)
            } catch {
                Self.logPolishPhase("model", startedAt: modelStart, succeeded: false)
                throw error
            }
            guard !Task.isCancelled, inputPolishRequestID == requestID else { return }
            guard inputText == originalInput else { return }

            if let review {
                guard terms.isEmpty, review.id == requestID, review.source == source else {
                    throw PolishReview.Failure.invalidReview
                }
                polishStatusMessage = nil
                polishReview = PolishReviewSession(review)
                announceAccessibility("Review \(review.items.count) possible corrections before polishing.")
                return
            }
            guard PolishReview.preservesReviewedTerms(terms, from: sourceText, in: result.polishedText) else {
                throw PolishReview.Failure.changedTerm
            }
            applyCompletedPolish(result, originalText: originalInput, draftID: writingRequest.source.draftID)
            errorMessage = nil
        } catch is CancellationError {
            guard inputPolishRequestID == requestID else { return }
            polishStatusMessage = "Canceled. Your original is unchanged."
            polishStatusTone = .information
        } catch {
            guard !Task.isCancelled, inputPolishRequestID == requestID else { return }
            guard inputText == originalInput else { return }
            if var session {
                session.warning = error.localizedDescription
                polishReview = session
                polishStatusMessage = nil
            } else {
                polishStatusMessage = error.localizedDescription
                polishStatusTone = .warning
                canRetryPolish = true
            }
        }

        isPolishingInput = false
    }

    nonisolated private static func logPolishPhase(
        _ phase: String,
        startedAt: ContinuousClock.Instant,
        succeeded: Bool
    ) {
        let duration = startedAt.duration(to: ContinuousClock().now)
        let milliseconds = Int(duration.components.seconds * 1_000)
            + Int(duration.components.attoseconds / 1_000_000_000_000_000)
        ZDraftLogger.polish.info(
            "Phase=\(phase, privacy: .public) duration_ms=\(milliseconds, privacy: .public) succeeded=\(succeeded, privacy: .public)"
        )
    }
}

struct TranslationVersion {
    let id = UUID()
    var text: String
    // Only the immutable provider output is eligible for a subsequent request.
    let generatedText: String?
    let comparisonText: String?

    init(text: String, isGenerated: Bool = true) {
        self.text = text
        generatedText = isGenerated ? text : nil
        comparisonText = generatedText.map(Self.comparisonText)
    }

    // Reordering clauses or correcting even one date or identifier can be meaningful.
    static func comparisonText(_ text: String) -> String {
        text.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private struct CachedTranslation {
    var versions: [TranslationVersion]
    var selectedVersionIndex: Int
    var input: String?
    var alternativeAttempt: Int
    var targetLanguage: TranslationLanguage?

    var selectedVersion: TranslationVersion? {
        guard versions.indices.contains(selectedVersionIndex) else { return nil }
        return versions[selectedVersionIndex]
    }
}

private struct AppliedPolishUndo {
    var draftID: UUID
    var originalText: String
    var polishedText: String
}
