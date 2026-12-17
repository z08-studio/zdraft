import Foundation

public struct SourceDraft: Codable, Equatable, Identifiable, Sendable {
    public static let maximumCustomTitleLength = 60

    public var id: UUID
    public var sessionID: UUID
    public var text: String
    public var createdAt: Date
    public var updatedAt: Date
    public var customTitle: String?
    public var pinnedAt: Date?
    /// Unix seconds preserve marking order across saves, including marks in the same second.
    public var toDoMarkedAt: TimeInterval?
    /// Retained only to migrate workspaces written before Message Archive replaced Hide.
    public var isHidden: Bool

    public init(
        id: UUID = UUID(),
        sessionID: UUID? = nil,
        text: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        customTitle: String? = nil,
        pinnedAt: Date? = nil,
        toDoMarkedAt: TimeInterval? = nil,
        isHidden: Bool = false
    ) {
        self.id = id
        self.sessionID = sessionID ?? id
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.customTitle = Self.normalizedCustomTitle(customTitle)
        self.pinnedAt = pinnedAt
        self.toDoMarkedAt = toDoMarkedAt
        self.isHidden = isHidden
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        if decoder.userInfo[.workspaceImport] != nil {
            for key in [CodingKeys.sessionID, .text, .createdAt, .updatedAt] where try container.decodeNil(forKey: key) {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Incomplete message.")
            }
        }
        self.init(
            id: id,
            sessionID: try container.decodeIfPresent(UUID.self, forKey: .sessionID) ?? id,
            text: try container.decodeIfPresent(String.self, forKey: .text) ?? "",
            createdAt: try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(),
            updatedAt: try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(),
            customTitle: try container.decodeIfPresent(String.self, forKey: .customTitle),
            pinnedAt: try container.decodeIfPresent(Date.self, forKey: .pinnedAt),
            toDoMarkedAt: try container.decodeIfPresent(TimeInterval.self, forKey: .toDoMarkedAt),
            isHidden: try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        )
    }

    public var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isPinned: Bool {
        pinnedAt != nil
    }

    public var isToDo: Bool { toDoMarkedAt != nil }

    public func sharesReorderGroup(with other: SourceDraft, toDosFirst: Bool) -> Bool {
        sessionID == other.sessionID && (!toDosFirst || isToDo == other.isToDo)
    }

    public var isEmptyDraft: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var messagePreview: String {
        text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Empty draft"
    }

    public static func normalizedCustomTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maximumCustomTitleLength))
    }
}

public extension Array where Element == SourceDraft {
    func orderedForSession(toDosFirst: Bool) -> Self {
        guard toDosFirst else { return self }
        return filter(\.isToDo) + filter { !$0.isToDo }
    }
}

public struct DraftHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let createdAt: Date
    public internal(set) var closedAt: Date
    public let customTitle: String?

    public init(draft: SourceDraft, closedAt: Date = Date()) {
        id = draft.id
        text = draft.text
        createdAt = draft.createdAt
        self.closedAt = closedAt
        customTitle = draft.customTitle
    }

    public var title: String {
        customTitle ?? Self.contentTitle(for: text)
    }

    private static func contentTitle(for text: String) -> String {
        let maximumLength = SourceDraft.maximumCustomTitleLength
        let firstUsefulLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        guard !firstUsefulLine.isEmpty else { return "Untitled draft" }
        guard firstUsefulLine.count > maximumLength else { return firstUsefulLine }
        return String(firstUsefulLine.prefix(maximumLength - 1)) + "…"
    }
}

public struct DraftSession: Codable, Equatable, Identifiable, Sendable {
    public static let maximumCustomTitleLength = 32

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var customTitle: String?
    public var pinnedAt: Date?
    public var selectedDraftID: UUID?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        customTitle: String? = nil,
        pinnedAt: Date? = nil,
        selectedDraftID: UUID? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.customTitle = Self.normalizedCustomTitle(customTitle)
        self.pinnedAt = pinnedAt
        self.selectedDraftID = selectedDraftID
    }

    public var isPinned: Bool {
        pinnedAt != nil
    }

    public static func normalizedCustomTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maximumCustomTitleLength))
    }

    public func displayTitle(messages: [SourceDraft], fallbackNumber: Int) -> String {
        if let customTitle { return customTitle }
        let source = messages
            .lazy
            .map(\.text)
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let source else { return "Session \(fallbackNumber)" }
        let firstUsefulLine = source
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let compact = firstUsefulLine
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !compact.isEmpty else { return "Session \(fallbackNumber)" }
        guard compact.count > Self.maximumCustomTitleLength else { return compact }
        return String(compact.prefix(Self.maximumCustomTitleLength - 1)) + "…"
    }
}

public struct SourceDraftCollection: Codable, Equatable, Sendable {
    public static let currentVersion = 10
    public static let maximumMessageCountPerSession = 50
    public var version: Int
    public var selectedDraftID: UUID?
    public var selectedSessionID: UUID?
    public var drafts: [SourceDraft]
    public var sessions: [DraftSession]

    public init(
        version: Int = Self.currentVersion,
        selectedDraftID: UUID? = nil,
        drafts: [SourceDraft],
        sessions: [DraftSession]? = nil,
        selectedSessionID: UUID? = nil
    ) {
        var seen = Set<UUID>()
        var normalizedDrafts = drafts
            .filter { seen.insert($0.id).inserted }
            .map { draft in
                var draft = draft
                draft.customTitle = SourceDraft.normalizedCustomTitle(draft.customTitle)
                return draft
            }
        if version < 2 {
            normalizedDrafts = normalizedDrafts.filter { $0.hasContent || $0.id == selectedDraftID }
        }

        var normalizedSessions = Self.normalizedSessions(
            sessions,
            drafts: normalizedDrafts,
            selectedDraftID: selectedDraftID
        )
        var knownSessionIDs = Set(normalizedSessions.map(\.id))
        for draft in normalizedDrafts where knownSessionIDs.insert(draft.sessionID).inserted {
            normalizedSessions.append(Self.derivedSession(
                id: draft.sessionID,
                drafts: normalizedDrafts,
                selectedDraftID: selectedDraftID
            ))
        }

        normalizedSessions = Self.sessionsByRecency(normalizedSessions)
        let sessionOrder = Dictionary(uniqueKeysWithValues: normalizedSessions.enumerated().map {
            ($0.element.id, $0.offset)
        })
        normalizedDrafts = normalizedDrafts.enumerated().sorted { lhs, rhs in
            let lhsOrder = sessionOrder[lhs.element.sessionID] ?? Int.max
            let rhsOrder = sessionOrder[rhs.element.sessionID] ?? Int.max
            return lhsOrder == rhsOrder ? lhs.offset < rhs.offset : lhsOrder < rhsOrder
        }.map(\.element)

        self.version = Self.currentVersion
        self.drafts = normalizedDrafts
        self.sessions = normalizedSessions
        // An explicit Session selection can refer to an empty Session. Only recover
        // missing metadata from existing Messages; opening a workspace never creates one.
        let selectedDraft = normalizedDrafts.first { $0.id == selectedDraftID }
        let resolvedSessionID = normalizedSessions.contains { $0.id == selectedSessionID }
            ? selectedSessionID
            : selectedDraft?.sessionID ?? normalizedSessions.first?.id
        self.selectedSessionID = resolvedSessionID
        let activeSession = normalizedSessions.first { $0.id == resolvedSessionID }
        self.selectedDraftID = selectedDraft?.sessionID == resolvedSessionID
            ? selectedDraft?.id
            : activeSession?.selectedDraftID
        updateSelectedDraftReference()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        guard version <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "This draft workspace requires a newer zDraft.")
        }
        let drafts = try container.decode([SourceDraft].self, forKey: .drafts)
        let sessions = try container.decodeIfPresent([DraftSession].self, forKey: .sessions)
        let draftID = try container.decodeIfPresent(UUID.self, forKey: .selectedDraftID)
        let sessionID = try container.decodeIfPresent(UUID.self, forKey: .selectedSessionID)
        self.init(version: version, selectedDraftID: draftID, drafts: drafts,
                  sessions: sessions, selectedSessionID: sessionID)
        if decoder.userInfo[.workspaceImport] != nil {
            guard version == Self.currentVersion, drafts == self.drafts, sessions == self.sessions,
                  selectedDraftID == draftID, selectedSessionID == sessionID else {
                throw DecodingError.dataCorruptedError(forKey: .drafts, in: container,
                                                       debugDescription: "Inconsistent workspace.")
            }
        }
    }

    public static var `default`: SourceDraftCollection {
        SourceDraftCollection(drafts: [], sessions: [])
    }

    public var selectedDraft: SourceDraft? { drafts.first { $0.id == selectedDraftID } }
    public var selectedSession: DraftSession? {
        sessions.first { $0.id == selectedSessionID }
    }

    public func drafts(inSession sessionID: UUID) -> [SourceDraft] {
        drafts.filter { $0.sessionID == sessionID }
    }

    public func title(forSession sessionID: UUID) -> String {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return "Session"
        }
        return sessions[index].displayTitle(
            messages: drafts(inSession: sessionID),
            fallbackNumber: index + 1
        )
    }

    public var canCreateDraft: Bool {
        guard let selectedSessionID else { return true }
        return drafts(inSession: selectedSessionID).count < Self.maximumMessageCountPerSession
    }

    public mutating func selectDraft(id: UUID) {
        guard let draft = drafts.first(where: { $0.id == id }) else { return }
        selectedSessionID = draft.sessionID
        selectedDraftID = id
        updateSelectedDraftReference()
    }

    public mutating func selectSession(id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        let messages = drafts(inSession: id)
        selectedSessionID = id
        selectedDraftID = messages.contains(where: { $0.id == session.selectedDraftID })
            ? session.selectedDraftID
            : messages.last?.id
        updateSelectedDraftReference()
    }

    public func draftID(offsetFromSelectionBy offset: Int) -> UUID? {
        guard let selectedSessionID else { return nil }
        let messages = drafts(inSession: selectedSessionID)
        guard !messages.isEmpty else { return nil }
        guard let selectedIndex = messages.firstIndex(where: { $0.id == selectedDraftID }) else {
            return offset < 0 ? messages.last?.id : messages.first?.id
        }
        let index = selectedIndex
        return messages[(index + offset % messages.count + messages.count) % messages.count].id
    }

    public mutating func updateSelectedDraftText(_ text: String, now: Date = Date()) {
        guard let index = drafts.firstIndex(where: { $0.id == selectedDraftID }), drafts[index].text != text else { return }
        drafts[index].text = text
        drafts[index].updatedAt = now
        if let sessionIndex = sessions.firstIndex(where: { $0.id == drafts[index].sessionID }) {
            sessions[sessionIndex].updatedAt = now
        }
        sortSessionsByRecency()
    }

    @discardableResult
    public mutating func renameSession(id: UUID, customTitle: String?, now: Date = Date()) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return false }
        let normalizedTitle = DraftSession.normalizedCustomTitle(customTitle)
        guard sessions[index].customTitle != normalizedTitle else { return false }
        sessions[index].customTitle = normalizedTitle
        sessions[index].updatedAt = now
        sortSessionsByRecency()
        return true
    }

    @discardableResult
    public mutating func setSessionPinned(id: UUID, isPinned: Bool, now: Date = Date()) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].isPinned != isPinned else { return false }

        sessions[index].pinnedAt = isPinned ? now : nil
        sessions[index].updatedAt = now
        sortSessionsByRecency()
        return true
    }

    @discardableResult
    public mutating func createDraft(now: Date = Date()) -> UUID? {
        guard canCreateDraft else { return nil }
        guard let sessionID = selectedSessionID else {
            createSession(now: now)
            return selectedDraftID
        }
        let draft = SourceDraft(sessionID: sessionID, createdAt: now, updatedAt: now)
        let sessionMessageIndices = drafts.indices.filter { drafts[$0].sessionID == sessionID }
        let insertionIndex = sessionMessageIndices.last.map { $0 + 1 } ?? drafts.endIndex
        drafts.insert(draft, at: insertionIndex)
        selectedDraftID = draft.id
        if let sessionIndex = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[sessionIndex].selectedDraftID = draft.id
            sessions[sessionIndex].updatedAt = now
        }
        sortSessionsByRecency()
        return draft.id
    }

    @discardableResult
    public mutating func createSession(customTitle: String? = nil, now: Date = Date()) -> UUID {
        let sessionID = UUID()
        let draft = SourceDraft(sessionID: sessionID, createdAt: now, updatedAt: now)
        let session = DraftSession(
            id: sessionID,
            createdAt: now,
            updatedAt: now,
            customTitle: customTitle,
            selectedDraftID: draft.id
        )
        sessions.append(session)
        drafts.append(draft)
        sortSessionsByRecency()
        selectedSessionID = sessionID
        selectedDraftID = draft.id
        return sessionID
    }

    /// Move only the participating rows so interleaved messages keep their manual positions.
    @discardableResult
    public mutating func moveDraft(id: UUID, before targetID: UUID?, toDosFirst: Bool = false, now: Date = Date()) -> Bool {
        guard let source = drafts.first(where: { $0.id == id }), targetID != id else { return false }
        let indices = drafts.indices.filter { source.sharesReorderGroup(with: drafts[$0], toDosFirst: toDosFirst) }
        var messages = indices.map { drafts[$0] }
        let previousOrder = messages.map(\.id)
        guard let sourceIndex = messages.firstIndex(where: { $0.id == id }) else { return false }
        if let targetID, !messages.contains(where: { $0.id == targetID }) { return false }

        let moved = messages.remove(at: sourceIndex)
        let targetIndex = targetID.flatMap { targetID in messages.firstIndex { $0.id == targetID } }
            ?? messages.endIndex
        messages.insert(moved, at: targetIndex)
        guard messages.map(\.id) != previousOrder else { return false }

        for (index, message) in zip(indices, messages) { drafts[index] = message }
        if let sessionIndex = sessions.firstIndex(where: { $0.id == source.sessionID }) {
            sessions[sessionIndex].updatedAt = now
        }
        sortSessionsByRecency()
        return true
    }

    @discardableResult
    public mutating func archiveDraft(id: UUID, toDosFirst: Bool = false, now: Date = Date()) -> SourceDraft? {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return nil }
        let sessionID = drafts[index].sessionID
        let sessionMessages = drafts(inSession: sessionID).orderedForSession(toDosFirst: toDosFirst)
        let archived = drafts.remove(at: index)
        let remaining = sessionMessages.filter { $0.id != id }
        let previousIndex = sessionMessages.firstIndex(where: { $0.id == id }) ?? 0
        let fallback = remaining.isEmpty ? nil : remaining[min(previousIndex, remaining.count - 1)].id

        if selectedDraftID == id {
            selectedDraftID = fallback
        }
        if let sessionIndex = sessions.firstIndex(where: { $0.id == sessionID }) {
            let rememberedID = sessions[sessionIndex].selectedDraftID
            if !remaining.contains(where: { $0.id == rememberedID }) {
                sessions[sessionIndex].selectedDraftID = fallback
            }
            sessions[sessionIndex].updatedAt = now
        }
        sortSessionsByRecency()
        return archived
    }

    @discardableResult
    public mutating func insertRestoredDraft(
        _ draft: SourceDraft,
        before targetID: UUID?,
        select: Bool,
        now: Date = Date()
    ) -> Bool {
        guard let sessionIndex = sessions.firstIndex(where: { $0.id == draft.sessionID }),
              !drafts.contains(where: { $0.id == draft.id }),
              drafts(inSession: draft.sessionID).count < Self.maximumMessageCountPerSession
        else { return false }

        let sessionIndices = drafts.indices.filter { drafts[$0].sessionID == draft.sessionID }
        let insertionIndex: Int
        if let targetID, let match = sessionIndices.first(where: { drafts[$0].id == targetID }) {
            insertionIndex = match
        } else {
            insertionIndex = sessionIndices.last.map { $0 + 1 } ?? drafts.endIndex
        }
        drafts.insert(draft, at: insertionIndex)
        sessions[sessionIndex].updatedAt = now
        if select || sessions[sessionIndex].selectedDraftID == nil {
            sessions[sessionIndex].selectedDraftID = draft.id
        }
        if select {
            selectedSessionID = draft.sessionID
            selectedDraftID = draft.id
        }
        sortSessionsByRecency()
        return true
    }

    /// Moves legacy hidden Messages through the same removal path used by Archive.
    /// Sessions may become empty; migration does not insert placeholder Messages.
    public mutating func archiveLegacyHiddenDrafts(now: Date = Date()) -> [SourceDraft] {
        let hiddenIDs = drafts.filter(\.isHidden).map(\.id)
        var archived: [SourceDraft] = []
        for id in hiddenIDs {
            if let draft = archiveDraft(id: id, now: now) {
                archived.append(draft)
            }
        }
        return archived
    }

    @discardableResult
    public mutating func archiveSession(id: UUID, now: Date = Date()) -> [SourceDraft]? {
        guard let sessionIndex = sessions.firstIndex(where: { $0.id == id }) else { return nil }
        let archived = drafts(inSession: id)
        let wasSelected = selectedSessionID == id
        sessions.remove(at: sessionIndex)
        drafts.removeAll { $0.sessionID == id }

        if sessions.isEmpty {
            selectedSessionID = nil
            selectedDraftID = nil
        } else if wasSelected {
            selectSession(id: sessions[min(sessionIndex, sessions.count - 1)].id)
        }
        return archived
    }

    private mutating func updateSelectedDraftReference() {
        guard let draft = selectedDraft,
              let sessionIndex = sessions.firstIndex(where: { $0.id == draft.sessionID }) else { return }
        sessions[sessionIndex].selectedDraftID = draft.id
    }

    private mutating func reorderDraftsBySession() {
        let sessionOrder = Dictionary(uniqueKeysWithValues: sessions.enumerated().map {
            ($0.element.id, $0.offset)
        })
        drafts = drafts.enumerated().sorted { lhs, rhs in
            let lhsOrder = sessionOrder[lhs.element.sessionID] ?? Int.max
            let rhsOrder = sessionOrder[rhs.element.sessionID] ?? Int.max
            return lhsOrder == rhsOrder ? lhs.offset < rhs.offset : lhsOrder < rhsOrder
        }.map(\.element)
    }

    private mutating func sortSessionsByRecency() {
        sessions = Self.sessionsByRecency(sessions)
        reorderDraftsBySession()
    }

    private static func sessionsByRecency(_ sessions: [DraftSession]) -> [DraftSession] {
        sessions.enumerated().sorted { lhs, rhs in
            if lhs.element.isPinned != rhs.element.isPinned { return lhs.element.isPinned }
            if lhs.element.updatedAt != rhs.element.updatedAt {
                return lhs.element.updatedAt > rhs.element.updatedAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func normalizedSessions(
        _ sessions: [DraftSession]?,
        drafts: [SourceDraft],
        selectedDraftID: UUID?
    ) -> [DraftSession] {
        guard let sessions else {
            var seen = Set<UUID>()
            return drafts.compactMap { draft in
                guard seen.insert(draft.sessionID).inserted else { return nil }
                return derivedSession(
                    id: draft.sessionID,
                    drafts: drafts,
                    selectedDraftID: selectedDraftID
                )
            }
        }

        var seen = Set<UUID>()
        return sessions.filter { seen.insert($0.id).inserted }.map { session in
            var session = session
            session.customTitle = DraftSession.normalizedCustomTitle(session.customTitle)
            let messages = drafts.filter { $0.sessionID == session.id }
            if !messages.contains(where: { $0.id == session.selectedDraftID }) {
                session.selectedDraftID = messages.last?.id
            }
            return session
        }
    }

    private static func derivedSession(
        id: UUID,
        drafts: [SourceDraft],
        selectedDraftID: UUID?
    ) -> DraftSession {
        let messages = drafts.filter { $0.sessionID == id }
        let first = messages.first
        let selected = messages.contains(where: { $0.id == selectedDraftID })
            ? selectedDraftID
            : messages.last?.id
        return DraftSession(
            id: id,
            createdAt: messages.map(\.createdAt).min() ?? Date(),
            updatedAt: messages.map(\.updatedAt).max() ?? Date(),
            customTitle: first?.customTitle,
            pinnedAt: first?.pinnedAt,
            selectedDraftID: selected
        )
    }
}
