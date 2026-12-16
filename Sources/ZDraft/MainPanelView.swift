import AppKit
import ZDraftCore
import SwiftUI

struct MainPanelView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: EditorViewModel
    @ObservedObject var providerSettings: ProviderSettingsStore
    let openProviderSettings: () -> Void
    @ObservedObject private var appearance = ZDraftAppearance.shared
    @StateObject private var toolbarTooltipPresenter = ZDraftToolbarTooltipPresenter()
    private let currentDate: () -> Date
    @State private var timestampReferenceDate: Date
    @ObservedObject private var documentState: DraftDocumentState
    @ObservedObject private var writingWindowState: WritingWindowState
    let openWritingWindow: (UUID) -> Void
    @StateObject private var sessionScrollState = DraftSessionScrollState()
    @StateObject private var draftReordering = DraftReorderingState()
    @State private var isInputFocused = false
    @State private var isDraftCopyFeedbackVisible = false
    @State private var draftCopyFeedbackTask: Task<Void, Never>?
    @State private var inputGuidanceMessage: String?
    @State private var inputGuidanceTask: Task<Void, Never>?
    @StateObject private var expansionState: DraftExpansionState
    private var expandedMessageIDs: Set<UUID> {
        get { expansionState.messageIDs }
        nonmutating set { expansionState.messageIDs = newValue }
    }
    @State private var sessionSidebarWidth: CGFloat
    private var isSessionSidebarCollapsed: Bool { viewModel.isSessionSidebarCollapsed }
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isSidebarDividerHovered = false
    @State private var pendingMessageAction: PendingMessageAction?
    @State private var toDoQuery = ""
    @State private var isToDoNavHovered = false
    @State private var isArchiveNavHovered = false

    private let messageActionSpacing: CGFloat = 2
    private let workspaceInset: CGFloat = 12
    private let newMessageControlHeight: CGFloat = 40
    private let sessionSidebarDividerWidth: CGFloat = 12
    private let collapsedSessionSidebarWidth: CGFloat = 44
    private let minimumEditorWidth: CGFloat = 420

    private var shouldFocusDraft: Bool {
        viewModel.presentedSearch == nil && !viewModel.isShowingToDos
            && viewModel.sessionRenameTarget == nil && viewModel.selectedSourceDraftID != nil
    }

    init(
        viewModel: EditorViewModel,
        providerSettings: ProviderSettingsStore = ProviderSettingsStore(),
        openProviderSettings: @escaping () -> Void = {},
        expansionState: DraftExpansionState = DraftExpansionState(),
        documentState: DraftDocumentState = DraftDocumentState(),
        writingWindowState: WritingWindowState = WritingWindowState(),
        currentDate: @escaping () -> Date = Date.init,
        openWritingWindow: @escaping (UUID) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.providerSettings = providerSettings
        self.openProviderSettings = openProviderSettings
        self.documentState = documentState
        self.writingWindowState = writingWindowState
        self.currentDate = currentDate
        _timestampReferenceDate = State(initialValue: currentDate())
        self.openWritingWindow = openWritingWindow
        _expansionState = StateObject(wrappedValue: expansionState)
        _sessionSidebarWidth = State(initialValue: viewModel.preferredSessionSidebarWidth)
    }

    var body: some View {
        ZStack {
            WorkspaceBackdrop()

            VStack(spacing: 10) {
                if providerSettings.providerStorageError != nil || (providerSettings.personalProvider == nil && !providerSettings.previous.isEmpty) {
                    cloudSetupBanner
                }
                if let error = viewModel.draftStorageError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Couldn’t save workspace: \(error)").lineLimit(2)
                        Spacer()
                        Button("Retry") { viewModel.retryDraftSave() }
                            .controlSize(.small)
                    }
                    .font(ZDraftTheme.Typography.status)
                    .foregroundStyle(ZDraftTheme.Palette.danger)
                    .padding(.horizontal, 10)
                }
                workspaceLayout
            }
            .padding(.horizontal, workspaceInset)
            .padding(.bottom, workspaceInset)
            .disabled(viewModel.presentedSearch != nil)
            .accessibilityHidden(viewModel.presentedSearch != nil)

            switch viewModel.presentedSearch {
            case .quickSwitcher:
                QuickSwitcherOverlay(
                    viewModel: viewModel,
                    onSelect: { item in
                        if let draftID = viewModel.openQuickSwitchItem(item) {
                            restoreSessionExpansion()
                            expandedMessageIDs.insert(draftID)
                            sessionScrollState.requestNavigation(to: draftID)
                        }
                    },
                    onClose: { viewModel.presentSearch(nil) }
                )
            case .archiveHistory:
                ArchiveHistoryOverlay(viewModel: viewModel, onClose: { viewModel.presentSearch(nil) })
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(ZDraftTheme.Palette.accent)
        .onAppear {
            isInputFocused = shouldFocusDraft
            restoreSessionExpansion()
        }
        .onDisappear {
            draftCopyFeedbackTask?.cancel()
            inputGuidanceTask?.cancel()
            toolbarTooltipPresenter.hideImmediately()
            pendingMessageAction = nil
        }
        .task(id: pendingMessageAction?.id) {
            guard let request = pendingMessageAction else { return }
            defer {
                if pendingMessageAction?.id == request.id { pendingMessageAction = nil }
            }
            // A title menu can target a collapsed message. Let its native editor
            // mount before starting an action that relies on that editor's undo history.
            for _ in 0..<60 {
                guard !Task.isCancelled,
                      pendingMessageAction?.id == request.id,
                      viewModel.selectedSourceDraftID == request.draftID,
                      expandedMessageIDs.contains(request.draftID) else { return }
                if viewModel.isSourceDraftReadyForAction(request.draftID) {
                    viewModel.performPreparedSourceDraftAction(request.action, draftID: request.draftID)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            guard !Task.isCancelled,
                  pendingMessageAction?.id == request.id,
                  viewModel.selectedSourceDraftID == request.draftID,
                  expandedMessageIDs.contains(request.draftID) else { return }
            viewModel.reportPreparedActionUnavailable(request.action)
        }
        .onChange(of: viewModel.draftCopyFeedbackTrigger) { _, _ in
            showDraftCopyFeedback()
        }
        .onChange(of: viewModel.isTranslationVisible) { _, isVisible in
            if !isVisible { isInputFocused = shouldFocusDraft }
        }
        .onChange(of: viewModel.inputText) { _, newValue in
            if !newValue.isEmpty {
                inputGuidanceMessage = nil
            }
        }
        .onChange(of: viewModel.selectedSourceDraftID) { _, id in
            let keepsExpandedThread = allMessagesExpanded
            inputGuidanceMessage = nil
            isInputFocused = shouldFocusDraft
            withAnimation(messageDisclosureAnimation) {
                if expansionState.sessionID != viewModel.selectedSourceSessionID {
                    restoreSessionExpansion()
                } else if let id, keepsExpandedThread {
                    expandedMessageIDs.insert(id)
                } else {
                    expandedMessageIDs = Set([id].compactMap { $0 })
                }
            }
            if pendingMessageAction?.draftID != id { pendingMessageAction = nil }
        }
        .onChange(of: viewModel.selectedSourceSessionID) { _, _ in
            draftReordering.end()
            restoreSessionExpansion()
        }
        .onChange(of: viewModel.isShowingToDos) { _, _ in
            isInputFocused = shouldFocusDraft
            pendingMessageAction = nil
            toolbarTooltipPresenter.hideImmediately()
        }
        .onChange(of: viewModel.sourceDrafts) { _, _ in
            reconcileExpandedMessages()
            documentState.retain(openIDs: Set(viewModel.sourceDrafts.map(\.id)))
        }
        .onChange(of: viewModel.sessionRenameTarget) { _, target in
            if target != nil {
                isInputFocused = false
            }
        }
        .onChange(of: viewModel.presentedSearch) { _, mode in
            isInputFocused = shouldFocusDraft
            if mode != nil { toolbarTooltipPresenter.hideImmediately() }
        }
    }

    @ViewBuilder
    private var cloudSetupBanner: some View {
        HStack(spacing: 9) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
            Text(providerSettings.accessMessage ?? "")
                .lineLimit(2)
            Spacer()
            Button("AI Providers") { openProviderSettings() }
                .controlSize(.small)

        }
        .font(ZDraftTheme.Typography.status)
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { SecondaryPanelBackground() }
        .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.surface, style: .continuous))
    }

    private var workspaceLayout: some View {
        GeometryReader { geometry in
            workspace(availableWidth: geometry.size.width)
        }
        .frame(minWidth: CGFloat(PanelPresentation.minimumContentWidth) - workspaceInset * 2)
    }

    private func workspace(availableWidth: CGFloat) -> some View {
        let sidebarWidth = isSessionSidebarCollapsed
            ? collapsedSessionSidebarWidth : resolvedSessionSidebarWidth(availableWidth: availableWidth)

        return HStack(spacing: 0) {
            sessionSidebar
                .frame(width: sidebarWidth)

            sessionSidebarDivider(availableWidth: availableWidth)

            VStack(spacing: 0) {
                if viewModel.isShowingToDos {
                    MessageToDoList(viewModel: viewModel, query: $toDoQuery, open: openToDoMessage)
                } else if viewModel.selectedSourceSessionID != nil {
                    sessionEditor
                } else {
                    emptyWorkspace
                }
                workspaceFeedbackBar
            }
            .zDraftPaper()
        }
    }

    private func openToDoMessage(_ id: UUID) {
        guard viewModel.openToDoMessage(id) else { return }
        restoreSessionExpansion()
        expandedMessageIDs.insert(id)
        sessionScrollState.requestNavigation(to: id)
        isInputFocused = true
    }

    @ViewBuilder
    private var workspaceFeedbackBar: some View {
        if let change = viewModel.lastToDoChange {
            feedbackBanner(
                message: change.current == nil ? "Marked as done." : "Marked as To Do.",
                undoLabel: "Undo To Do change",
                dismissLabel: "Dismiss To Do feedback",
                undo: viewModel.undoToDoChange,
                dismiss: viewModel.dismissToDoFeedback
            )
        } else if viewModel.lastArchivedDraftUndo != nil {
            feedbackBanner(
                message: "Draft archived.",
                undoLabel: "Undo archive draft",
                dismissLabel: "Dismiss archive feedback",
                undo: {
                    if let id = viewModel.undoArchiveDraft() {
                        expandedMessageIDs.insert(id)
                        sessionScrollState.requestNavigation(to: id)
                        isInputFocused = true
                    }
                },
                dismiss: viewModel.dismissArchiveFeedback
            )
        }
    }

    private func feedbackBanner(
        message: String,
        undoLabel: String,
        dismissLabel: String,
        undo: @escaping () -> Void,
        dismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(message)
            Button("Undo", action: undo)
                .buttonStyle(ZDraftIconButtonStyle(size: 22, feedbackColor: ZDraftTheme.Palette.accent, isLabeled: true))
                .accessibilityLabel(undoLabel)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(ZDraftIconButtonStyle(size: 22))
                .accessibilityLabel(dismissLabel)
        }
        .font(ZDraftTheme.Typography.status)
        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(ZDraftTheme.Palette.surfaceSubtle)
        .overlay(alignment: .top) { Divider().overlay(ZDraftTheme.Palette.divider) }
        .onHover { viewModel.setFeedbackHoverPaused($0) }
        .transition(.opacity)
    }

    private var emptyWorkspace: some View {
        VStack(spacing: 12) {
            Text("No draft sessions")
                .font(ZDraftTheme.Typography.workspaceTitle)
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)
            Text("Create a session to start writing.")
                .font(ZDraftTheme.Typography.control)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            Button(action: beginNewSession) {
                Label("New session", systemImage: "plus")
            }
            .buttonStyle(ZDraftPrimaryActionButtonStyle(.newSession))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("empty-workspace")
    }

    private func beginNewSession() {
        toolbarTooltipPresenter.hideImmediately()
        if isSessionSidebarCollapsed {
            if viewModel.createSourceSession(customTitle: nil) {
                isInputFocused = true
            }
        } else {
            isInputFocused = false
            _ = viewModel.createInlineSession()
        }
    }

    private func sessionSidebarDivider(availableWidth: CGFloat) -> some View {
        ZStack {
            Color.clear
            if !isSessionSidebarCollapsed {
                Capsule()
                    .fill(isSidebarDividerHovered || sidebarDragStartWidth != nil
                        ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.textSecondary.opacity(0.24))
                    .frame(width: 2, height: 34)
            }
        }
        .frame(width: sessionSidebarDividerWidth)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if sidebarDragStartWidth == nil {
                        sidebarDragStartWidth = resolvedSessionSidebarWidth(
                            availableWidth: availableWidth
                        )
                    }
                    let startingWidth = sidebarDragStartWidth
                        ?? resolvedSessionSidebarWidth(availableWidth: availableWidth)
                    sessionSidebarWidth = clampedSessionSidebarWidth(
                        startingWidth + value.translation.width,
                        availableWidth: availableWidth
                    )
                }
                .onEnded { _ in
                    sidebarDragStartWidth = nil
                    let width = resolvedSessionSidebarWidth(availableWidth: availableWidth)
                    sessionSidebarWidth = width
                    viewModel.persistSessionSidebarWidth(width)
                }
        )
        .onTapGesture(count: 2) {
            let width = clampedSessionSidebarWidth(
                CGFloat(AppConfiguration.defaultSessionSidebarWidth),
                availableWidth: availableWidth
            )
            sessionSidebarWidth = width
            viewModel.persistSessionSidebarWidth(width)
        }
        .onHover { isHovering in
            isSidebarDividerHovered = isHovering
            (isHovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
        }
        .help("Drag to resize the Draft sessions sidebar · Double-click to reset")
        .accessibilityElement()
        .accessibilityLabel("Resize Draft sessions sidebar")
        .accessibilityValue("\(Int(resolvedSessionSidebarWidth(availableWidth: availableWidth))) points")
        .accessibilityIdentifier("session-sidebar-divider")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                adjustSessionSidebarWidth(by: 16, availableWidth: availableWidth)
            case .decrement:
                adjustSessionSidebarWidth(by: -16, availableWidth: availableWidth)
            @unknown default:
                break
            }
        }
        .allowsHitTesting(!isSessionSidebarCollapsed)
        .accessibilityHidden(isSessionSidebarCollapsed)
        .zIndex(1)
    }

    private func resolvedSessionSidebarWidth(availableWidth: CGFloat) -> CGFloat {
        clampedSessionSidebarWidth(sessionSidebarWidth, availableWidth: availableWidth)
    }

    private func clampedSessionSidebarWidth(_ width: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let minimumWidth = CGFloat(AppConfiguration.minimumSessionSidebarWidth)
        let maximumWidth = min(
            CGFloat(AppConfiguration.maximumSessionSidebarWidth),
            max(
                minimumWidth,
                availableWidth - minimumEditorWidth - sessionSidebarDividerWidth
            )
        )
        return min(max(width, minimumWidth), maximumWidth)
    }

    private func adjustSessionSidebarWidth(by delta: CGFloat, availableWidth: CGFloat) {
        let width = clampedSessionSidebarWidth(
            resolvedSessionSidebarWidth(availableWidth: availableWidth) + delta,
            availableWidth: availableWidth
        )
        sessionSidebarWidth = width
        viewModel.persistSessionSidebarWidth(width)
    }

    private var sessionSidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: toggleSessionSidebar) {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(ZDraftIconButtonStyle(size: 24))
                .zDraftToolbarTooltip(
                    ZDraftToolbarTooltip(isSessionSidebarCollapsed ? "Expand Draft sessions" : "Collapse Draft sessions"),
                    presenter: toolbarTooltipPresenter
                )
                .accessibilityLabel(isSessionSidebarCollapsed ? "Expand Draft sessions" : "Collapse Draft sessions")
                .accessibilityValue(isSessionSidebarCollapsed ? "Collapsed" : "Expanded")
                .accessibilityIdentifier("toggle-session-sidebar")

                if !isSessionSidebarCollapsed {
                    Text("Draft sessions")
                        .font(ZDraftTheme.Typography.sectionLabel)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 2) {
                        searchMessagesButton
                        newSessionButton
                    }
                    .fixedSize()
                }
            }
            .frame(height: 44)
            .padding(.horizontal, 5)

            if isSessionSidebarCollapsed {
                VStack(spacing: 4) {
                    searchMessagesButton
                    newSessionButton
                }
                .padding(.top, 8)
                Spacer(minLength: 0)
            } else {
                sessionSidebarList
            }

            VStack(spacing: 5) {
                toDoSidebarButton
                archiveHistorySidebarButton
            }
            .padding(.horizontal, isSessionSidebarCollapsed ? 3 : 0)
            .padding(.top, 8)
            .padding(.bottom, 2)
        }
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session sidebar")
        .accessibilityIdentifier(isSessionSidebarCollapsed ? "session-sidebar-collapsed" : "session-sidebar-expanded")
    }

    private var toDoSidebarButton: some View {
        let count = viewModel.toDoCount
        let selected = viewModel.isShowingToDos
        return Button(action: viewModel.toggleToDos) {
            HStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "checklist")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ZDraftTheme.Palette.success)
                        .frame(width: 18)
                    if isSessionSidebarCollapsed && count > 0 {
                        Circle()
                            .fill(ZDraftTheme.Palette.accent)
                            .frame(width: 6, height: 6)
                            .offset(x: 4, y: -3)
                    }
                }
                if !isSessionSidebarCollapsed {
                    Text("To Do")
                        .font(ZDraftTheme.Typography.navigationLabel)
                    Spacer(minLength: 0)
                    sidebarCount(count, selected: selected)
                }
            }
            .frame(maxWidth: .infinity, alignment: isSessionSidebarCollapsed ? .center : .leading)
            .padding(.horizontal, isSessionSidebarCollapsed ? 0 : 12)
            .frame(height: 38)
            .foregroundStyle(
                selected
                    ? ZDraftTheme.Palette.accent
                    : isToDoNavHovered ? ZDraftTheme.Palette.textPrimary : ZDraftTheme.Palette.textSecondary
            )
            .fontWeight(selected ? .semibold : .medium)
            .zDraftNavigationRow(selected: selected, hovered: isToDoNavHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isToDoNavHovered = $0 }
        .help(selected ? "Return to active session" : "To Do · \(count) pending")
        .accessibilityLabel("To Do")
        .accessibilityValue("\(count) pending")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("show-to-dos")
    }

    private var archiveHistorySidebarButton: some View {
        let count = viewModel.archivedMessageCount
        let summary = count.map { $0 == 1 ? "1 archived message" : "\($0) archived messages" }
        return Button { viewModel.presentSearch(.archiveHistory) } label: {
            HStack(spacing: 8) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ZDraftTheme.Palette.violet)
                    .frame(width: 18)
                if !isSessionSidebarCollapsed {
                    Text("Archive History")
                        .font(ZDraftTheme.Typography.navigationLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Spacer(minLength: 0)
                    sidebarCount(count)
                }
            }
            .frame(maxWidth: .infinity, alignment: isSessionSidebarCollapsed ? .center : .leading)
            .padding(.horizontal, isSessionSidebarCollapsed ? 0 : 12)
            .frame(height: 38)
            .foregroundStyle(isArchiveNavHovered ? ZDraftTheme.Palette.textPrimary : ZDraftTheme.Palette.textSecondary)
            .background(isArchiveNavHovered ? ZDraftTheme.Palette.accent.opacity(0.1) : .clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zDraftGlassControl(radius: 19)
        .onHover { isArchiveNavHovered = $0 }
        .help(summary.map { "Search Archive History · \($0)" } ?? "Search Archive History")
        .accessibilityLabel("Archive History")
        .accessibilityValue(summary ?? "")
        .accessibilityIdentifier("open-archive-history")
    }

    @ViewBuilder
    private func sidebarCount(_ count: Int?, selected: Bool = false) -> some View {
        if let count, count > 0 {
            Text(String(count))
                .font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(selected ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.textSecondary)
                .fixedSize()
                .frame(minWidth: 22, alignment: .trailing)
        }
    }

    private func toggleSessionSidebar() {
        toolbarTooltipPresenter.hideImmediately()
        viewModel.sessionRenameTarget = nil
        isSidebarDividerHovered = false
        sidebarDragStartWidth = nil
        NSCursor.arrow.set()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            viewModel.persistSessionSidebarCollapsed(!isSessionSidebarCollapsed)
        }
    }

    private var searchMessagesButton: some View {
        let shortcut = viewModel.quickSwitcherShortcut
        return Button {
            toolbarTooltipPresenter.hideImmediately()
            viewModel.toggleQuickSwitcher()
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .buttonStyle(ZDraftIconButtonStyle(size: 24))
        .zDraftToolbarTooltip(
            ZDraftToolbarTooltip("Search messages and sessions", shortcut: shortcut.isAssigned ? shortcut.displayString : nil),
            presenter: toolbarTooltipPresenter
        )
        .accessibilityLabel("Search messages and sessions")
        .accessibilityHint("Search active messages, sessions, and To Dos")
        .accessibilityIdentifier("open-quick-switcher")
    }

    private var newSessionButton: some View {
        Button(action: beginNewSession) {
            Image(systemName: "plus")
        }
        .buttonStyle(ZDraftIconButtonStyle(size: 24))
        .zDraftToolbarTooltip(ZDraftToolbarTooltip("New session"), presenter: toolbarTooltipPresenter)
        .accessibilityLabel("New Session")
        .accessibilityHint("Creates a new draft session and focuses its title")
        .accessibilityIdentifier("new-session")
    }

    private var sessionSidebarList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(indexedSessions, id: \.element.id) { item in
                        sessionSidebarRow(item)
                    }
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 1)
            }
            .onAppear {
                if let id = viewModel.selectedSourceSessionID {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: viewModel.selectedSourceSessionID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private var indexedSessions: [(offset: Int, element: DraftSession)] {
        Array(viewModel.sourceSessions.enumerated())
    }

    private func sessionSidebarRow(
        _ item: (offset: Int, element: DraftSession)
    ) -> some View {
        let target = SessionRenameTarget.sidebar(item.element.id)
        return SourceSessionSidebarRow(
            session: item.element,
            number: item.offset + 1,
            title: viewModel.sessionTitle(item.element.id),
            messageCount: viewModel.sourceDrafts.filter { $0.sessionID == item.element.id }.count,
            isSelected: !viewModel.isShowingToDos && item.element.id == viewModel.selectedSourceSessionID,
            isRenaming: viewModel.sessionRenameTarget == target,
            select: {
                if viewModel.sessionRenameTarget != target { viewModel.sessionRenameTarget = nil }
                viewModel.selectSourceSession(item.element.id)
                isInputFocused = shouldFocusDraft
            },
            beginRename: { beginSessionRename(target) },
            finishRename: { finishSessionRename(target, title: $0, returnFocusToEditor: $1) },
            setPinned: { isPinned in
                viewModel.setSourceSessionPinned(item.element.id, isPinned: isPinned)
                isInputFocused = true
            },
            canArchive: viewModel.canArchiveSourceSession(item.element.id),
            archive: { viewModel.archiveSourceSession(item.element.id) }
        )
        .id(item.element.id)
    }

    private var messageActionDivider: some View {
        Rectangle()
            .fill(ZDraftTheme.Palette.border)
            .frame(width: 1, height: 15)
            .accessibilityHidden(true)
    }

    private func messageHeaderActions(for draft: SourceDraft) -> some View {
        HStack(spacing: messageActionSpacing) {
            messageActionDivider

            if let status = viewModel.polishStatusMessage, usesCompactPolishStatus {
                compactPolishStatus(status)
                    .padding(.trailing, 6)
            }

            Button {
                isInputFocused = true
                guard !viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    showInputGuidance("Type something before polishing.")
                    return
                }

                viewModel.polishInput()
            } label: {
                if viewModel.isPolishingInput {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Label("Polish", systemImage: "wand.and.stars")
                        .labelStyle(.iconOnly)
                }
            }
            .buttonStyle(ZDraftIconButtonStyle(size: 26))
            .controlSize(.small)
            .disabled(viewModel.polishInProgress)
            .configuredKeyboardShortcut(viewModel.polishInputShortcut)
            .zDraftToolbarTooltip(
                polishTooltip,
                presenter: toolbarTooltipPresenter
            )
            .accessibilityLabel("Polish Message")
            .accessibilityHint(polishAccessibilityHint)

            translationHeaderAction

            Button {
                viewModel.copyDraft()
            } label: {
                Label("Copy message", systemImage: isDraftCopyFeedbackVisible ? "checkmark" : "doc.on.doc")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(ZDraftIconButtonStyle(
                size: 26,
                feedbackColor: isDraftCopyFeedbackVisible ? ZDraftTheme.Palette.success : nil
            ))
            .disabled(viewModel.inputText.isEmpty)
            .zDraftToolbarTooltip(
                copyTooltip,
                presenter: toolbarTooltipPresenter
            )
            .accessibilityLabel("Copy message")
            .accessibilityHint("Copies the current message to the clipboard")

            Button { openWritingWindow(draft.id) } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(ZDraftIconButtonStyle(size: 26))
            .help("Open in writing window")
            .accessibilityLabel("Open in writing window")
            .accessibilityIdentifier("open-writing-window")

            Menu {
                messageMenuItems(for: draft)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More message actions")
            .accessibilityLabel("More message actions")
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Actions for active message")
    }

    private var newMessageTooltip: ZDraftToolbarTooltip {
        guard viewModel.canCreateSourceDraft else {
            return ZDraftToolbarTooltip(
                "Draft limit reached",
                detail: "This session already contains 50 saved drafts"
            )
        }
        let shortcut = viewModel.newDraftShortcut
        return ZDraftToolbarTooltip("New draft", shortcut: shortcut.isAssigned ? shortcut.displayString : nil)
    }

    private var newMessageAccessibilityHint: String {
        guard viewModel.canCreateSourceDraft else {
            return "This session already contains 50 saved drafts"
        }
        let shortcut = viewModel.newDraftShortcut
        let hint = "Creates a new draft in this session."
        return shortcut.isAssigned ? "\(hint) Shortcut \(shortcut.accessibilityDescription)" : hint
    }

    private var polishTooltip: ZDraftToolbarTooltip {
        if viewModel.isPolishingInput {
            return ZDraftToolbarTooltip(
                "Polishing message",
                detail: "The completed rewrite will replace this message. You can undo it."
            )
        }

        return ZDraftToolbarTooltip(
            "Polish message",
            detail: "Checks uncertain terms with your AI provider before rewriting",
            shortcut: viewModel.polishInputShortcut.displayString
        )
    }

    private var polishAccessibilityHint: String {
        guard !viewModel.isPolishingInput else {
            return polishTooltip.detail ?? polishTooltip.title
        }
        return "\(polishTooltip.detail ?? "Organizes this message"). Shortcut \(viewModel.polishInputShortcut.displayString)"
    }

    private var copyTooltip: ZDraftToolbarTooltip {
        if viewModel.inputText.isEmpty {
            return ZDraftToolbarTooltip(
                "Nothing to copy",
                detail: "Type in the message first"
            )
        }
        return ZDraftToolbarTooltip(
            isDraftCopyFeedbackVisible ? "Copied" : "Copy message"
        )
    }

    private var translationHeaderAction: some View {
        Button {
            viewModel.performTranslationCommand()
        } label: {
            if viewModel.isLoading && viewModel.isTranslationVisible {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Label(translationTooltip.title, systemImage: translationToolbarSymbol)
                    .labelStyle(.iconOnly)
            }
        }
        .buttonStyle(ZDraftIconButtonStyle(size: 26))
        .configuredKeyboardShortcut(viewModel.translateShortcut)
        .zDraftToolbarTooltip(
            translationTooltip,
            presenter: toolbarTooltipPresenter
        )
        .accessibilityLabel(translationTooltip.title)
        .accessibilityHint(translationToolbarAccessibilityHint)
        .disabled(!viewModel.canPerformTranslationCommand)
    }

    private var translationToolbarSymbol: String {
        viewModel.canReopenTranslation || viewModel.outputText.isEmpty ? "translate" : "arrow.clockwise"
    }

    private var translationTooltip: ZDraftToolbarTooltip {
        guard viewModel.hasDraftContent else {
            return ZDraftToolbarTooltip(
                "Translation unavailable",
                detail: "Type in the message first"
            )
        }
        if viewModel.canReopenTranslation {
            return ZDraftToolbarTooltip(
                "Show translation",
                detail: "Reopens the translation below this message",
                shortcut: viewModel.translateShortcut.displayString
            )
        }
        if viewModel.isLoading {
            return ZDraftToolbarTooltip(
                "Translation in progress",
                detail: "Use Cancel in the translation area to stop it"
            )
        }
        if viewModel.isOutputStale {
            return ZDraftToolbarTooltip(
                "Update translation",
                shortcut: viewModel.translateShortcut.displayString
            )
        }
        if !viewModel.outputText.isEmpty {
            return ZDraftToolbarTooltip(
                "Try another translation",
                shortcut: viewModel.translateShortcut.displayString
            )
        }
        return ZDraftToolbarTooltip(
            "Translate to \(viewModel.selectedTargetLanguage.displayName)",
            shortcut: viewModel.translateShortcut.displayString
        )
    }

    private var translationToolbarAccessibilityHint: String {
        if let detail = translationTooltip.detail { return detail }
        return "Generates a fresh \(viewModel.selectedTargetLanguage.displayName) translation below the active message. Shortcut \(viewModel.translateShortcut.displayString)"
    }

    private func beginSessionRename(_ target: SessionRenameTarget) {
        isInputFocused = false
        viewModel.sessionRenameTarget = target
    }

    private func finishSessionRename(_ target: SessionRenameTarget, title: String?, returnFocusToEditor: Bool) {
        if let title { viewModel.renameSourceSession(target.sessionID, customTitle: title) }
        guard viewModel.sessionRenameTarget == target else { return }
        viewModel.sessionRenameTarget = nil
        if returnFocusToEditor { isInputFocused = shouldFocusDraft }
    }

    @ViewBuilder
    private func sessionHeaderTitle(_ sessionID: UUID) -> some View {
        let target = SessionRenameTarget.header(sessionID)
        let title = viewModel.sessionTitle(sessionID)
        let icon = Image(systemName: "doc.text.fill")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(ZDraftTheme.Palette.sessionTint(sessionID))
            .accessibilityHidden(true)
        Group {
            if viewModel.sessionRenameTarget == target {
                HStack(spacing: 10) {
                    icon
                    InlineSessionTitleField(title: title, prompt: "Session name") {
                        finishSessionRename(target, title: $0, returnFocusToEditor: $1)
                    }
                    .frame(maxWidth: 360)
                    .id(sessionID)
                    .accessibilityIdentifier("session-header-title-field")
                }
            } else {
                Button { beginSessionRename(target) } label: {
                    HStack(spacing: 10) {
                        icon
                        Text(verbatim: title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(title) · Rename session")
                .accessibilityHint("Rename this session")
                .accessibilityIdentifier("session-header-title")
            }
        }
        .font(ZDraftTheme.Typography.workspaceTitle)
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
    }

    private var sessionEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let sessionID = viewModel.selectedSourceSessionID {
                    sessionHeaderTitle(sessionID)
                }

                Spacer(minLength: 0)

                if displayedMessages.count > 1 {
                    Button(allMessagesExpanded ? "Collapse others" : "Expand all") {
                        withAnimation(messageDisclosureAnimation) {
                            toggleAllMessages()
                        }
                    }
                    .buttonStyle(ZDraftIconButtonStyle(size: 24, isLabeled: true))
                    .font(ZDraftTheme.Typography.messageControl)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .frame(maxWidth: MessageEditorLayout.maximumContentWidth)
            .padding(.horizontal, MessageEditorLayout.horizontalMargin)
            .frame(maxWidth: .infinity)

            GeometryReader { geometry in
                DraftSessionViewport(
                    state: sessionScrollState,
                    sessionID: viewModel.selectedSourceSessionID,
                    firstMessageID: displayedMessages.first?.id,
                    selectedID: viewModel.selectedSourceDraftID,
                    reorderRevision: viewModel.selectedDraftReorderRevision
                ) {
                    VStack(spacing: MessageEditorLayout.messageSpacing) {
                        ForEach(displayedMessages) { draft in
                            messageSection(draft, availableSize: geometry.size)
                        }
                        newDraftButton
                            .accessibilityIdentifier("session-footer-new-draft")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .frame(height: newMessageControlHeight)
                            .padding(.trailing, 14)
                            .padding(.bottom, 12)
                    }
                    .frame(maxWidth: MessageEditorLayout.maximumContentWidth, alignment: .top)
                    .padding(.horizontal, MessageEditorLayout.horizontalMargin)
                    .padding(.top, MessageEditorLayout.messageSpacing)
                    .frame(width: max(1, geometry.size.width), alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .coordinateSpace(name: "session-document")
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        sessionScrollState.contentGeometryDidChange()
                    }
                    .tint(ZDraftTheme.Palette.accent)
                } header: {
                    if let draft = displayedMessages.first(where: { $0.id == viewModel.selectedSourceDraftID }),
                       expandedMessageIDs.contains(draft.id) {
                        messageHeader(draft, availableSize: geometry.size,
                                      canReorder: viewModel.reorderableDraftIDs(for: draft).count > 1)
                            .background { ActiveMessageHeaderBackground() }
                            .overlay(alignment: .bottom) { Divider().overlay(ZDraftTheme.Palette.divider) }
                            .tint(ZDraftTheme.Palette.accent)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZDraftTheme.Palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session drafts")
        .onAppear { timestampReferenceDate = currentDate() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemClockDidChange),
                   NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main)) { _ in
            timestampReferenceDate = currentDate()
        }
    }

    private var messageDisclosureAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    private func toggleMessage(_ id: UUID) {
        if viewModel.selectedSourceDraftID == id, expandedMessageIDs.contains(id) {
            guard viewModel.commitDraftEditing?() != false else { return }
            isInputFocused = false
            withAnimation(messageDisclosureAnimation) { _ = expandedMessageIDs.remove(id) }
        } else if viewModel.selectSourceDraft(id) {
            withAnimation(messageDisclosureAnimation) { _ = expandedMessageIDs.insert(id) }
            isInputFocused = true
        }
    }

    private func messageHeader(_ draft: SourceDraft, availableSize: CGSize, canReorder: Bool) -> some View {
        let isSelected = draft.id == viewModel.selectedSourceDraftID
        let isExpanded = expandedMessageIDs.contains(draft.id)
        let toggle = { toggleMessage(draft.id) }
        let readableWidth = min(MessageEditorLayout.maximumContentWidth,
                                availableSize.width - 2 * MessageEditorLayout.horizontalMargin)

        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(messageDisclosureAnimation, value: isExpanded)
                        .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                        .frame(width: 8, height: 24)
                        .contentShape(Rectangle().inset(by: -3))
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)

                messageToDoControl(for: draft, isSelected: isSelected)

                Button(action: toggle) {
                    Text(verbatim: draft.messagePreview)
                        .font(ZDraftTheme.Typography.messagePreview)
                        .italic(draft.isEmptyDraft)
                        .fontWeight(isSelected && !isExpanded && !draft.isEmptyDraft ? .medium : .regular)
                        .foregroundStyle(
                            draft.isEmptyDraft
                                ? ZDraftTheme.Palette.textTertiary
                                : isSelected
                                    ? ZDraftTheme.Palette.textPrimary
                                    : ZDraftTheme.Palette.textSecondary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: MessageEditorLayout.summaryHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay {
                    if canReorder {
                        DraftTitleDragSource(
                            item: DraftOrderItem(sessionID: draft.sessionID, draftID: draft.id),
                            preview: draft.text, availableWidth: readableWidth,
                            state: draftReordering, scrollState: sessionScrollState, click: toggle
                        )
                        .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: MessageEditorLayout.maximumPreviewWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: toggle)
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(draft.isToDo ? "To Do: \(draft.messagePreview)" : "Draft: \(draft.messagePreview)")
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityAction(named: Text("Move up")) { moveDraftUp(draft) }
                .accessibilityAction(named: Text("Move down")) { moveDraftDown(draft) }
            }
            .frame(maxWidth: .infinity)
            .layoutPriority(1)

            HStack(spacing: 8) {
                if isSelected, isExpanded {
                    messageHeaderActions(for: draft)
                }

                MessageTimestamp(updatedAt: draft.updatedAt, referenceDate: timestampReferenceDate)

                HStack(spacing: messageActionSpacing) {
                    if isExpanded && !isSelected {
                        messageActionDivider
                    }
                    Button {
                        viewModel.archiveSourceDraft(draft.id)
                    } label: {
                        Image(systemName: "archivebox")
                    }
                    .buttonStyle(ZDraftIconButtonStyle(size: 24))
                    .disabled(!viewModel.canArchiveSourceDraft(draft.id))
                    .help("Archive draft")
                    .accessibilityLabel("Archive draft: \(draft.messagePreview)")
                    .accessibilityIdentifier("archive-draft-\(draft.id.uuidString)")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: MessageEditorLayout.summaryHeight)
        .contextMenu {
            messageMenuItems(for: draft)
        }
    }

    private func messageToDoControl(for draft: SourceDraft, isSelected: Bool) -> some View {
        let action = draft.isToDo ? "Mark as Done" : "Mark as To Do"
        let shortcut = viewModel.toggleToDoShortcut
        return Group {
            if draft.isToDo {
                InteractiveToDoBadge {
                    viewModel.setMessageToDo(draft.id, isToDo: false)
                }
            } else {
                Button {
                    viewModel.setMessageToDo(draft.id, isToDo: true)
                } label: {
                    Image(systemName: "flag")
                }
                .buttonStyle(ZDraftIconButtonStyle(size: 26))
            }
        }
        .fixedSize()
        .zDraftToolbarTooltip(
            ZDraftToolbarTooltip(action, shortcut: isSelected && shortcut.isAssigned ? shortcut.displayString : nil),
            presenter: toolbarTooltipPresenter
        )
        .accessibilityLabel(action)
    }

    private func messageSection(
        _ draft: SourceDraft,
        availableSize: CGSize
    ) -> some View {
        let isSelected = draft.id == viewModel.selectedSourceDraftID
        let isExpanded = expandedMessageIDs.contains(draft.id)
        let isHighlighted = viewModel.highlightedDraftID == draft.id
        let reorderableIDs = viewModel.reorderableDraftIDs(for: draft)

        return VStack(spacing: 0) {
            messageHeader(draft, availableSize: availableSize, canReorder: reorderableIDs.count > 1)
                .background {
                    if isHighlighted {
                        ZDraftTheme.Palette.accentSoft
                    } else if isExpanded && isSelected {
                        ActiveMessageHeaderBackground()
                    } else if isExpanded {
                        ZDraftTheme.Palette.surfaceSubtle
                    }
                }
                .overlay(alignment: .bottom) {
                    if isExpanded {
                        Rectangle()
                            .fill(ZDraftTheme.Palette.divider)
                            .frame(height: 1)
                    }
                }

            MessageDisclosureBody(isExpanded: isExpanded, animation: messageDisclosureAnimation,
                                  onSettled: { sessionScrollState.disclosureDidSettle(for: draft.id) }) {
                messageBody(draft, isSelected: isSelected)
            }
        }
        .modifier(DraftMessageSurface(
            isExpanded: isExpanded,
            isActive: isSelected && isExpanded,
            isHighlighted: isHighlighted
        ))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isHighlighted)
        .fixedSize(horizontal: false, vertical: true)
        .background(DraftMessageAnchor(id: draft.id, state: sessionScrollState))
        .draftReorderInsertionGap(draftID: draft.id, state: draftReordering)
        .draftReorderDropTarget(
            draftID: draft.id,
            sessionID: draft.sessionID,
            orderedDraftIDs: reorderableIDs,
            headerHeight: MessageEditorLayout.summaryHeight,
            state: draftReordering,
            move: { viewModel.moveSourceDraft($0, before: $1) }
        )
    }

    @ViewBuilder
    private func messageBody(_ draft: SourceDraft, isSelected: Bool) -> some View {
        if isSelected {
            activeMessageEditor(for: draft.id)
                .padding(.leading, 41)
                .padding(.trailing, 14)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("session-document")).minY } action: { _ in
                    sessionScrollState.contentGeometryDidChange()
                }
        } else {
            messageReadingPreview(draft.isEmptyDraft ? "Click to write…" : draft.text)
                .font(ZDraftTheme.Typography.editorBody)
                .italic(draft.isEmptyDraft)
                .foregroundStyle(draft.isEmptyDraft ? ZDraftTheme.Palette.textTertiary : ZDraftTheme.Palette.textSecondary)
                .lineSpacing(MessageEditorLayout.lineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: MessageEditorLayout.bodyLineHeight, alignment: .topLeading)
                .padding(.leading, 41 + MessageEditorLayout.textHorizontalInset)
                .padding(.trailing, 14 + MessageEditorLayout.textHorizontalInset)
                .padding(.top, MessageEditorLayout.bodyVerticalInset)
                .padding(.bottom, MessageEditorLayout.bodyBottomInset)
                .contentShape(Rectangle())
                .onTapGesture { if viewModel.selectSourceDraft(draft.id) { isInputFocused = true } }
        }
    }

    @ViewBuilder
    private func messageReadingPreview(_ text: String) -> some View {
        let paragraphs = text.split(separator: /\R[ \t]*\R/, omittingEmptySubsequences: false)
        if paragraphs.count > 1 {
            VStack(alignment: .leading, spacing: MessageEditorLayout.previewParagraphSpacing) {
                ForEach(paragraphs.indices, id: \.self) { index in
                    Text(verbatim: String(paragraphs[index]))
                }
            }
        } else {
            Text(verbatim: text)
        }
    }

    private struct PendingMessageAction {
        let id = UUID()
        let draftID: UUID
        let action: SourceDraftAction
    }

    private func startMessageAction(_ action: SourceDraftAction, for draftID: UUID) {
        pendingMessageAction = nil
        guard viewModel.prepareSourceDraftAction(draftID) else { return }
        expandedMessageIDs.insert(draftID)
        isInputFocused = true
        pendingMessageAction = PendingMessageAction(draftID: draftID, action: action)
    }

    @ViewBuilder
    private func messageMenuItems(for draft: SourceDraft) -> some View {
        let text = draft.id == viewModel.selectedSourceDraftID ? viewModel.inputText : draft.text
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isActive = draft.id == viewModel.selectedSourceDraftID

        Button { openWritingWindow(draft.id) } label: {
            Label("Open in writing window", systemImage: "arrow.up.left.and.arrow.down.right")
        }

        Button {
            viewModel.copySourceDraft(draft.id)
        } label: {
            Label("Copy message", systemImage: "doc.on.doc")
        }
        .disabled(text.isEmpty)

        if hasText {
            Button {
                startMessageAction(.polish, for: draft.id)
            } label: {
                Label("Polish message", systemImage: "wand.and.stars")
            }
            .disabled(isActive && viewModel.polishInProgress)

            Button {
                startMessageAction(.translate, for: draft.id)
            } label: {
                Label(isActive && viewModel.canReopenTranslation ? "Show translation" : "Translate message",
                      systemImage: "translate")
            }
            .disabled(isActive && !viewModel.canPerformTranslationCommand)
        }

        Divider()
        Button {
            viewModel.setMessageToDo(draft.id, isToDo: !draft.isToDo)
        } label: {
            Label(draft.isToDo ? "Mark as Done" : "Mark as To Do",
                  systemImage: draft.isToDo ? "checkmark.square" : "flag")
        }
        Divider()
        draftMoveActions(for: draft)
        Divider()

        Button {
            viewModel.archiveSourceDraft(draft.id)
        } label: {
            Label("Archive message", systemImage: "archivebox")
        }
        .disabled(!viewModel.canArchiveSourceDraft(draft.id))

        Button(role: .destructive) {
            pendingMessageAction = nil
            guard viewModel.prepareSourceDraftAction(draft.id) else { return }
            expandedMessageIDs.insert(draft.id)
            isInputFocused = true
            viewModel.clearInput()
        } label: {
            Label("Clear message", systemImage: "eraser")
        }
        .disabled(text.isEmpty)
    }

    @ViewBuilder
    private func draftMoveActions(for draft: SourceDraft) -> some View {
        let ids = viewModel.reorderableDraftIDs(for: draft)
        Button("Move draft up") { moveDraftUp(draft) }
            .disabled(ids.first == draft.id)
        Button("Move draft down") { moveDraftDown(draft) }
            .disabled(ids.last == draft.id)
    }

    private func moveDraftUp(_ draft: SourceDraft) {
        let ids = viewModel.reorderableDraftIDs(for: draft)
        guard let index = ids.firstIndex(of: draft.id), index > 0 else { return }
        viewModel.moveSourceDraft(draft.id, before: ids[index - 1])
    }

    private func moveDraftDown(_ draft: SourceDraft) {
        let ids = viewModel.reorderableDraftIDs(for: draft)
        guard let index = ids.firstIndex(of: draft.id), index + 1 < ids.count else { return }
        viewModel.moveSourceDraft(draft.id, before: ids.dropFirst(index + 2).first)
    }

    private func activeMessageEditor(for draftID: UUID) -> some View {
        VStack(spacing: 0) {
            if let accessMessage = viewModel.writingAccessMessage {
                writingAccessStatus(accessMessage)
                Divider()
                    .overlay(ZDraftTheme.Palette.divider)
            } else if let statusMessage = viewModel.polishStatusMessage, !usesCompactPolishStatus {
                polishStatus(statusMessage)
                Divider()
                    .overlay(ZDraftTheme.Palette.divider)
            }

            DraftDocumentEditor(
                viewModel: viewModel,
                isSourceFocused: $isInputFocused,
                sourcePlaceholder: inputGuidanceMessage ?? "Type in any language",
                documentState: documentState,
                scrollState: sessionScrollState,
                isSuspended: writingWindowState.isPresented || viewModel.presentedSearch != nil,
                draftID: draftID
            )
            if let review = viewModel.polishReview, !writingWindowState.isPresented, viewModel.presentedSearch == nil {
                PolishReviewPanel(editor: viewModel, session: review, scrollState: sessionScrollState)
                    .id(review.id)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
            }
        }
    }

    private var usesCompactPolishStatus: Bool {
        viewModel.isPolishingInput || viewModel.polishStatusTone == .success
    }

    private func compactPolishStatus(_ message: String) -> some View {
        HStack(spacing: 6) {
            if viewModel.isPolishingInput {
                ProgressView().controlSize(.mini)
                Button("Cancel") { viewModel.cancelPolish(); isInputFocused = true }
                    .help("Cancel polish; your current message stays available")
            } else {
                Image(systemName: polishStatusSymbol).foregroundStyle(polishStatusColor)
                if viewModel.canUndoAppliedPolish {
                    Button("Undo") { viewModel.undoAppliedPolish(); isInputFocused = true }
                        .help("Restore the message from before this polish")
                } else {
                    Text(message).foregroundStyle(ZDraftTheme.Palette.textSecondary)
                }
            }
        }
        .font(ZDraftTheme.Typography.status)
        .buttonStyle(.plain)
        .fixedSize()
        .help(message)
        .accessibilityLabel(viewModel.isPolishingInput ? "Polishing message" : message)
    }

    private func polishStatus(_ statusMessage: String) -> some View {
        HStack(spacing: 7) {
            if viewModel.isPolishingInput {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: polishStatusSymbol)
                    .foregroundStyle(polishStatusColor)
            }

            Text(statusMessage)
                .font(ZDraftTheme.Typography.status)
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if viewModel.canUndoAppliedPolish {
                Button("Undo") {
                    viewModel.undoAppliedPolish()
                    isInputFocused = true
                }
                .controlSize(.small)
                .help("Restore the message from before this polish")
            }

            if viewModel.isPolishingInput {
                Button("Cancel") { viewModel.cancelPolish(); isInputFocused = true }
                    .controlSize(.small)
            } else {
                if viewModel.canRetryPolish {
                    Button("Retry") { viewModel.polishInput() }.controlSize(.small)
                }
                Button {
                    viewModel.dismissPolishStatus()
                } label: {
                    Label("Dismiss", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .help("Dismiss")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func writingAccessStatus(_ message: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(ZDraftTheme.Palette.accent)
            Text(message)
                .font(ZDraftTheme.Typography.status)
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("AI Providers", action: openProviderSettings)
                .controlSize(.small)
            Button {
                viewModel.dismissWritingAccessMessage()
            } label: {
                Label("Dismiss", systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var displayedMessages: [SourceDraft] {
        viewModel.messagesInSelectedSession
    }

    private var allMessagesExpanded: Bool {
        let ids = Set(displayedMessages.map(\.id))
        return ids.count > 1 && ids.isSubset(of: expandedMessageIDs)
    }

    private func toggleAllMessages() {
        expansionState.toggleAll(visibleIDs: Set(displayedMessages.map(\.id)),
                                 selectedID: viewModel.selectedSourceDraftID)
    }

    private func restoreSessionExpansion() {
        expansionState.restore(sessionID: viewModel.selectedSourceSessionID,
                               selectedID: viewModel.selectedSourceDraftID,
                               visibleIDs: Set(displayedMessages.map(\.id)))
    }

    private func reconcileExpandedMessages() {
        expansionState.reconcile(sessionID: viewModel.selectedSourceSessionID,
                                 visibleIDs: Set(displayedMessages.map(\.id)),
                                 sessionIDs: Set(viewModel.sourceSessions.map(\.id)))
    }

    private var newDraftButton: some View {
        Button {
            viewModel.createSourceDraft()
            isInputFocused = true
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white, ZDraftTheme.Palette.primaryFill)
                Text("New draft")
                Spacer(minLength: 12)
                if viewModel.newDraftShortcut.isAssigned {
                    Text(viewModel.newDraftShortcut.displayString)
                        .font(ZDraftTheme.Typography.buttonLabel)
                        .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                }
            }
        }
        .buttonStyle(ZDraftPrimaryActionButtonStyle(.newDraft))
        .disabled(!viewModel.canCreateSourceDraft)
        .zDraftToolbarTooltip(newMessageTooltip, presenter: toolbarTooltipPresenter)
        .accessibilityLabel("New draft")
        .accessibilityHint(newMessageAccessibilityHint)
    }

    private var polishStatusSymbol: String {
        switch viewModel.polishStatusTone {
        case .information:
            "info.circle.fill"
        case .success:
            "checkmark.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        }
    }

    private var polishStatusColor: Color {
        switch viewModel.polishStatusTone {
        case .information:
            ZDraftTheme.Palette.accent
        case .success:
            ZDraftTheme.Palette.success
        case .warning:
            ZDraftTheme.Palette.warning
        }
    }

    private func showDraftCopyFeedback() {
        isDraftCopyFeedbackVisible = true
        draftCopyFeedbackTask?.cancel()
        draftCopyFeedbackTask = Task {
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            isDraftCopyFeedbackVisible = false
        }
    }

    private func showInputGuidance(_ message: String) {
        withAnimation(.easeOut(duration: 0.12)) {
            inputGuidanceMessage = message
        }

        inputGuidanceTask?.cancel()
        inputGuidanceTask = Task {
            try? await Task.sleep(for: .seconds(2.4))

            await MainActor.run {
                guard inputGuidanceMessage == message else { return }
                withAnimation(.easeIn(duration: 0.2)) {
                    inputGuidanceMessage = nil
                }
            }
        }
    }

}

private struct InteractiveToDoBadge: View {
    let complete: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: complete) {
            HStack(spacing: 3) {
                Image(systemName: "flag.fill")
                    .font(.system(size: 9, weight: .bold))
                Text("To Do")
            }
            .font(ZDraftTheme.Typography.chip)
            .foregroundStyle(ZDraftTheme.Palette.toDoText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                isHovered ? ZDraftTheme.Palette.toDoText.opacity(0.22) : ZDraftTheme.Palette.toDoBackground,
                in: RoundedRectangle(cornerRadius: 3, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(isHovered ? ZDraftTheme.Palette.accentBorder : Color.clear, lineWidth: 1)
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct DraftMessageSurface: ViewModifier {
    let isExpanded: Bool
    let isActive: Bool
    let isHighlighted: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDraftTheme.Radius.message, style: .continuous)
        return content
            .background(ZDraftTheme.Palette.surface)
            .clipShape(shape)
            .overlay(alignment: .leading) {
                if isActive {
                    Capsule()
                        .fill(ZDraftTheme.Palette.accent)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                }
            }
            .overlay(alignment: .top) {
                if isHighlighted {
                    shape.strokeBorder(ZDraftTheme.Palette.accent, lineWidth: 1.5)
                } else if isActive {
                    shape.strokeBorder(ZDraftTheme.Palette.accentBorder, lineWidth: 1)
                } else if isExpanded {
                    shape.strokeBorder(ZDraftTheme.Palette.border, lineWidth: 1)
                } else {
                    Rectangle().fill(ZDraftTheme.Palette.divider).frame(height: 1)
                }
            }
    }
}

private extension View {
    @ViewBuilder
    func configuredKeyboardShortcut(_ shortcut: KeyboardShortcutConfiguration) -> some View {
        if let keyEquivalent = shortcut.menuKeyEquivalent?.first,
           let modifierFlags = shortcut.menuModifierFlags {
            keyboardShortcut(
                KeyEquivalent(keyEquivalent),
                modifiers: EventModifiers(keyboardShortcutModifierFlags: modifierFlags)
            )
        } else {
            self
        }
    }
}

private extension EventModifiers {
    init(keyboardShortcutModifierFlags flags: UInt) {
        self = []
        if flags & KeyboardShortcutConfiguration.commandModifierFlag != 0 { insert(.command) }
        if flags & KeyboardShortcutConfiguration.controlModifierFlag != 0 { insert(.control) }
        if flags & KeyboardShortcutConfiguration.optionModifierFlag != 0 { insert(.option) }
        if flags & KeyboardShortcutConfiguration.shiftModifierFlag != 0 { insert(.shift) }
    }
}

private struct InlineSessionTitleField: View {
    let title: String
    let prompt: String
    let onFinish: (String?, Bool) -> Void

    @State private var text: String
    @State private var finished = false
    @FocusState private var isFocused: Bool

    init(title: String, prompt: String, onFinish: @escaping (String?, Bool) -> Void) {
        self.title = title
        self.prompt = prompt
        self.onFinish = onFinish
        _text = State(initialValue: title)
    }

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .task {
                await Task.yield()
                if !Task.isCancelled { isFocused = true }
            }
            .onSubmit { finish(save: true, returnFocusToEditor: true) }
            .onExitCommand { finish(save: false, returnFocusToEditor: true) }
            .onChange(of: title) { oldTitle, newTitle in
                if text == oldTitle { text = newTitle }
            }
            .onChange(of: text) { _, value in
                if value.count > DraftSession.maximumCustomTitleLength {
                    text = String(value.prefix(DraftSession.maximumCustomTitleLength))
                }
            }
            .onChange(of: isFocused) { _, focused in
                if !focused { finish(save: true, returnFocusToEditor: false) }
            }
            .onDisappear { finish(save: true, returnFocusToEditor: false) }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(ZDraftTheme.Palette.surface, in: RoundedRectangle(cornerRadius: 3))
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .stroke(ZDraftTheme.Palette.accentBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .background {
                SessionTitleClickBoundary { finish(save: true, returnFocusToEditor: false) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel("Session name")
    }

    private func finish(save: Bool, returnFocusToEditor: Bool) {
        guard !finished else { return }
        finished = true
        onFinish(save && text != title ? text : nil, returnFocusToEditor)
    }
}

// Empty space and many native controls leave a text field as first responder on macOS.
private struct SessionTitleClickBoundary: NSViewRepresentable {
    let save: () -> Void

    func makeNSView(context: Context) -> BoundaryView { BoundaryView() }
    func updateNSView(_ view: BoundaryView, context: Context) { view.save = save }

    final class BoundaryView: NSView {
        var save: (() -> Void)?
        private var mouseMonitor: Any?
        private var pressedOutside = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(commit),
                name: NSWindow.didResignKeyNotification, object: window)
            let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown]
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                let outside = !self.bounds.intersection(self.visibleRect).contains(point)
                if event.type == .leftMouseDown {
                    self.pressedOutside = outside
                } else if outside && event.type == .rightMouseDown {
                    DispatchQueue.main.async { [weak self] in self?.commit() }
                } else if outside && self.pressedOutside {
                    // Saving can reorder the sidebar. Wait until the user releases the original row.
                    self.commit()
                }
                return event
            }
        }

        @objc private func commit() {
            guard let window else { return }
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
               bounds.intersects(convert(editor.bounds, from: editor)) {
                // Let the field editor commit marked input before SwiftUI reads the title.
                window.makeFirstResponder(nil)
            }
            save?()
        }
    }
}

private struct SourceSessionSidebarRow: View {
    let session: DraftSession
    let number: Int
    let title: String
    let messageCount: Int
    let isSelected: Bool
    let isRenaming: Bool
    let select: () -> Void
    let beginRename: () -> Void
    let finishRename: (String?, Bool) -> Void
    let setPinned: (Bool) -> Void
    let canArchive: Bool
    let archive: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let tint = ZDraftTheme.Palette.sessionTint(session.id)
        let marker = Image(systemName: session.isPinned ? "pin.fill" : "circle.fill")
            .font(.system(size: session.isPinned ? 12 : 10, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 18)
            .accessibilityHidden(true)
        HStack(spacing: 8) {
            if isRenaming {
                marker
                InlineSessionTitleField(title: session.customTitle ?? "", prompt: "Session \(number) (optional)",
                                        onFinish: finishRename)
                    .font(ZDraftTheme.Typography.navigationLabel)
                    .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                    .accessibilityIdentifier("inline-session-title")
            } else {
                Button(action: select) {
                    HStack(spacing: 8) {
                        marker
                        Text(verbatim: title)
                            .font(ZDraftTheme.Typography.navigationLabel)
                            .fontWeight(isSelected ? .semibold : .medium)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 0)
                    }
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded { beginRename() }
                )

                ZStack(alignment: .trailing) {
                    if isHovered {
                        Menu {
                            sessionMenuItems
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Session actions")
                        .accessibilityLabel("Actions for \(title)")
                    } else {
                        Text(String(messageCount))
                            .font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                            .frame(minWidth: 20, minHeight: 20)
                            .background(isSelected ? tint.opacity(0.17) : .clear, in: Capsule())
                    }
                }
                .frame(width: 22, height: 22, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .foregroundStyle(isSelected ? ZDraftTheme.Palette.textPrimary : ZDraftTheme.Palette.textSecondary)
        .zDraftNavigationRow(selected: isSelected, hovered: isHovered)
        .contentShape(Rectangle())
        .contextMenu { sessionMenuItems }
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: isHovered)
        .help("\(title) · \(messageCount) message\(messageCount == 1 ? "" : "s")")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(session.isPinned ? "Pinned" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var sessionMenuItems: some View {
        Button {
            beginRename()
        } label: {
            Label("Rename…", systemImage: "pencil")
        }

        Button {
            setPinned(!session.isPinned)
        } label: {
            Label(
                session.isPinned ? "Unpin" : "Pin",
                systemImage: session.isPinned ? "pin.slash" : "pin"
            )
        }

        Divider()

        Button(action: archive) {
            Label("Archive Session", systemImage: "archivebox")
        }
        .disabled(!canArchive)
    }
}

struct MainPanelTitlebarControlsView: View {
    @ObservedObject var configStore: ConfigStore
    let resetMainWindow: () -> Void
    let openSettings: () -> Void

    private var floatsAboveOthers: Binding<Bool> {
        Binding(get: { configStore.configuration.mainWindowFloatsAboveOthers }, set: { floats in
            var next = configStore.configuration
            next.mainWindowFloatsAboveOthers = floats
            _ = configStore.save(next)
        })
    }

    var body: some View {
        let floats = configStore.configuration.mainWindowFloatsAboveOthers
        HStack(spacing: 2) {
            Toggle(isOn: floatsAboveOthers) {
                Image(systemName: floats ? "pin.fill" : "pin")
            }
            .toggleStyle(.button)
            .buttonStyle(ZDraftIconButtonStyle(size: 24, feedbackColor: floats ? ZDraftTheme.Palette.accent : nil))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .help(floats ? "Stop floating above other windows" : "Float above other windows")
            .accessibilityLabel("Float above other windows")
            .accessibilityIdentifier("float-main-window")

            Button(action: resetMainWindow) {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(ZDraftIconButtonStyle(size: 24))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .help("Reset window position and size")
            .accessibilityLabel("Reset window position and size")
            .accessibilityIdentifier("reset-main-window")

            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(ZDraftIconButtonStyle(size: 24))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .padding(3)
        .zDraftGlassControl(radius: 16)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

struct MainPanelTitleView: View {
    var isDevelopment = ApplicationEnvironment.current.isDevelopment

    static var windowTitle: String {
        ApplicationEnvironment.current.displayName
    }

    var body: some View {
        HStack(spacing: 6) {
            ZDraftBrandMark(size: 19)

            Text(ApplicationEnvironment.productName)
                .font(.system(size: 16.5, weight: .semibold))
                .tracking(-0.35)
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)

            if isDevelopment {
                Text("DEV")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(ZDraftTheme.Palette.surfaceRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ApplicationEnvironment.productDisplayName(isDevelopment: isDevelopment))
    }
}
