import SwiftUI
import ZDraftCore

struct MessageToDoList: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: EditorViewModel
    @Binding var query: String
    let open: (UUID) -> Void

    @State private var searchFocusTrigger = 0
    @State private var selectedItemID: UUID?

    var body: some View {
        let messages = viewModel.toDoMessages(matching: query)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(ZDraftTheme.Palette.success)
                        .accessibilityHidden(true)
                    Text("To Do").font(ZDraftTheme.Typography.workspaceTitle)
                    if viewModel.toDoCount > 0 {
                        Text("\(viewModel.toDoCount)")
                            .font(ZDraftTheme.Typography.metadata)
                            .foregroundStyle(ZDraftTheme.Palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ZDraftTheme.Palette.accentSoft, in: Capsule())
                    }
                }
                Spacer(minLength: 4)
                DraftSearchField(
                    query: $query,
                    prompt: "Search messages or sessions",
                    label: "Search To Do",
                    clearLabel: "Clear To Do search",
                    focusTrigger: searchFocusTrigger,
                    onExitWhenEmpty: { viewModel.hideToDos() }
                )
                .frame(maxWidth: 250)

                Button {
                    searchFocusTrigger += 1
                } label: {
                    EmptyView()
                }
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
            }
            .frame(height: 50)
            .padding(.horizontal, 14)
            .frame(maxWidth: MessageEditorLayout.maximumContentWidth)
            .padding(.horizontal, MessageEditorLayout.horizontalMargin)
            .frame(maxWidth: .infinity)

            Divider().overlay(ZDraftTheme.Palette.divider)

            if messages.isEmpty {
                if viewModel.toDoCount == 0 {
                    ContentUnavailableView(
                        "No to-dos",
                        systemImage: "checklist",
                        description: Text("Choose “Mark as To Do” or press \(viewModel.toggleToDoShortcut.displayString) on a message to find it here.")
                    )
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(messages) { item in
                                MessageToDoRow(
                                    item: item,
                                    isKeyboardSelected: selectedItemID == item.id,
                                    reduceMotion: reduceMotion,
                                    open: { open(item.id) },
                                    complete: { viewModel.setMessageToDo(item.id, isToDo: false) },
                                    copyMessage: { _ = viewModel.copySourceDraft(item.id) },
                                    archiveMessage: { viewModel.archiveSourceDraft(item.id) }
                                )
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 6)
                        .frame(maxWidth: MessageEditorLayout.maximumContentWidth)
                        .padding(.horizontal, MessageEditorLayout.horizontalMargin)
                        .padding(.top, MessageEditorLayout.messageSpacing)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: selectedItemID) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ZDraftTheme.Palette.surface)
        .onKeyPress(.downArrow) {
            moveSelection(in: messages, by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(in: messages, by: -1)
            return .handled
        }
        .onKeyPress(.return) {
            guard let id = selectedItemID ?? messages.first?.id else { return .ignored }
            open(id)
            return .handled
        }
        .onExitCommand {
            if !query.isEmpty {
                query = ""
            } else {
                viewModel.hideToDos()
            }
        }
        .onChange(of: messages.map(\.id)) { _, ids in
            if let selectedItemID, !ids.contains(selectedItemID) {
                self.selectedItemID = ids.first
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("To Do messages")
    }

    private func moveSelection(in messages: [MessageToDoItem], by delta: Int) {
        guard !messages.isEmpty else { return }
        guard let current = selectedItemID,
              let index = messages.firstIndex(where: { $0.id == current }) else {
            selectedItemID = delta >= 0 ? messages.first?.id : messages.last?.id
            return
        }
        let next = min(max(index + delta, 0), messages.count - 1)
        selectedItemID = messages[next].id
    }
}

private struct MessageToDoRow: View {
    let item: MessageToDoItem
    let isKeyboardSelected: Bool
    let reduceMotion: Bool
    let open: () -> Void
    let complete: () -> Bool
    let copyMessage: () -> Void
    let archiveMessage: () -> Void

    @State private var isRowHovered = false
    @State private var isCheckboxHovered = false
    @State private var isCompleting = false
    @State private var isCopied = false
    @State private var copyTask: Task<Void, Never>?

    private var title: String { item.draft.messagePreview }

    private var formattedMarkedTime: String {
        let date = Date(timeIntervalSince1970: item.markedAt)
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: triggerCompletion) {
                Image(systemName: checkboxSymbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(
                        isCompleting || isCheckboxHovered
                            ? ZDraftTheme.Palette.accent
                            : ZDraftTheme.Palette.textSecondary
                    )
                    .frame(width: 26, height: 26)
                    .background {
                        RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact)
                            .fill(isCheckboxHovered ? ZDraftTheme.Palette.accentSoft.opacity(0.6) : Color.clear)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isCheckboxHovered = $0 }
            .help("Mark as Done")
            .accessibilityLabel("Mark as Done: \(title)")
            .accessibilityIdentifier("complete-to-do-\(item.id)")

            Button(action: open) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: title)
                            .font(ZDraftTheme.Typography.messagePreview)
                            .foregroundStyle(
                                isCompleting
                                    ? ZDraftTheme.Palette.textTertiary
                                    : ZDraftTheme.Palette.textPrimary
                            )
                            .strikethrough(isCompleting, color: ZDraftTheme.Palette.textTertiary)
                            .lineLimit(1)
                        Text(verbatim: item.sessionTitle)
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open in \(item.sessionTitle)")
            .accessibilityLabel("Open in \(item.sessionTitle): \(title)")
            .accessibilityIdentifier("open-to-do-\(item.id)")

            if (isRowHovered || isCopied) && !item.draft.isEmptyDraft {
                Button {
                    copyMessage()
                    showCopyFeedback()
                } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(ZDraftIconButtonStyle(
                    size: 24,
                    feedbackColor: isCopied ? ZDraftTheme.Palette.success : nil
                ))
                .help(isCopied ? "Copied" : "Copy message")
                .accessibilityLabel("Copy message: \(title)")
            }

            Text(formattedMarkedTime)
                .font(ZDraftTheme.Typography.metadata)
                .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                .fixedSize()

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isRowHovered ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.textTertiary)
        }
        .padding(.horizontal, 8)
        .background {
            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.message, style: .continuous)
                .fill(rowBackground)
        }
        .overlay {
            if isKeyboardSelected {
                RoundedRectangle(cornerRadius: ZDraftTheme.Radius.message, style: .continuous)
                    .strokeBorder(ZDraftTheme.Palette.accentBorder, lineWidth: 1)
            }
        }
        .opacity(isCompleting ? 0.58 : 1)
        .onHover { isRowHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isRowHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isCompleting)
        .onDisappear {
            copyTask?.cancel()
        }
        .contextMenu {
            Button(action: open) {
                Label("Open in \(item.sessionTitle)", systemImage: "arrow.turn.down.right")
            }
            Button {
                copyMessage()
                showCopyFeedback()
            } label: {
                Label("Copy message", systemImage: "doc.on.doc")
            }
            .disabled(item.draft.isEmptyDraft)
            Button(action: triggerCompletion) {
                Label("Mark as Done", systemImage: "checkmark.square")
            }
            Divider()
            Button(action: archiveMessage) {
                Label("Archive message", systemImage: "archivebox")
            }
        }
    }

    private var checkboxSymbol: String {
        if isCompleting { return "checkmark.square.fill" }
        if isCheckboxHovered { return "checkmark.square" }
        return "square"
    }

    private var rowBackground: Color {
        if isKeyboardSelected { return ZDraftTheme.Palette.accentSoft.opacity(0.45) }
        if isRowHovered { return ZDraftTheme.Palette.surfaceSubtle.opacity(0.72) }
        return .clear
    }

    private func triggerCompletion() {
        guard !isCompleting else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.17)) {
            isCompleting = complete()
        } completion: {
            isCompleting = false
        }
    }

    private func showCopyFeedback() {
        isCopied = true
        copyTask?.cancel()
        copyTask = Task {
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            isCopied = false
        }
    }
}
