import SwiftUI
import ZDraftCore

struct ArchiveHistoryOverlay: View {
    @ObservedObject var viewModel: EditorViewModel
    let onClose: () -> Void

    var body: some View {
        WorkspaceSearchPanel(
            mode: .archiveHistory, query: $viewModel.draftHistoryQuery,
            isSearching: viewModel.isSearchingDraftHistory, onClose: onClose
        ) {
            ArchiveHistoryResults(viewModel: viewModel)
        } footer: {
            Label("Archive History", systemImage: "archivebox")
            Spacer()
            if !viewModel.isSearchingDraftHistory, viewModel.draftHistoryError == nil {
                let count = viewModel.draftHistory.count
                Text("\(count)\(viewModel.hasMoreDraftHistory ? "+" : "") \(count == 1 ? "message" : "messages")")
                    .monospacedDigit()
            }
        }
    }
}

struct ArchiveHistoryView: View {
    @ObservedObject var viewModel: EditorViewModel
    var showsHeader = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeader {
                Text("Archive History")
                    .font(.headline)
            }
            Text("Every archived Message stays on this Mac. Expand a row to read or copy its contents.")
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)

            DraftSearchField(query: $viewModel.draftHistoryQuery, prompt: "Search titles and message text",
                             label: "Search archive history", clearLabel: "Clear archive search",
                             progressLabel: viewModel.isSearchingDraftHistory ? "Searching archive history" : nil)
            ArchiveHistoryResults(viewModel: viewModel)
                .zDraftSurface()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Expanding a history entry leaves the current draft in place.
private struct ArchiveHistoryResults: View {
    @ObservedObject var viewModel: EditorViewModel
    @State private var expandedIDs: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            if let error = viewModel.draftHistoryError {
                HStack {
                    Text(error)
                    Spacer()
                    Button("Retry") { viewModel.loadMoreDraftHistory() }
                }
                .foregroundStyle(ZDraftTheme.Palette.danger)
                .padding(10)
            }

            if viewModel.draftHistory.isEmpty && viewModel.draftHistoryError == nil && !viewModel.isSearchingDraftHistory {
                if viewModel.isFilteringDraftHistory {
                    WorkspaceSearchEmptyState(title: "No matching messages",
                                              detail: "Try fewer keywords or clear the search to see all archived messages.")
                } else {
                    WorkspaceSearchEmptyState(title: "No archived messages yet",
                                              detail: "Messages with text appear here when you archive them or their session.")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(viewModel.draftHistory) { entry in
                            historyRow(entry)
                        }
                        if viewModel.hasMoreDraftHistory && viewModel.draftHistoryError == nil {
                            Button("Load older Messages") { viewModel.loadMoreDraftHistory() }
                                .disabled(viewModel.isSearchingDraftHistory)
                                .padding(12)
                        }
                    }
                    .padding(6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { viewModel.reloadDraftHistory() }
        .onChange(of: viewModel.sourceDrafts.map(\.id)) { _, _ in
            viewModel.reloadDraftHistory()
        }
        .onChange(of: viewModel.draftHistoryQuery) { _, _ in
            expandedIDs.removeAll()
        }
    }

    private func historyRow(_ entry: DraftHistoryEntry) -> some View {
        ArchiveHistoryRowView(
            entry: entry,
            isExpanded: expandedIDs.contains(entry.id),
            toggleExpanded: {
                if expandedIDs.contains(entry.id) {
                    expandedIDs.remove(entry.id)
                } else {
                    expandedIDs.insert(entry.id)
                }
            },
            copyText: { _ = viewModel.copyPlainText(entry.text, announcement: "Archived message copied") },
            canRestore: viewModel.canCreateSourceDraft && !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            restoreAsDraft: { _ = viewModel.createDraftFromSavedText(entry.text) }
        )
    }
}

private struct ArchiveHistoryRowView: View {
    let entry: DraftHistoryEntry
    let isExpanded: Bool
    let toggleExpanded: () -> Void
    let copyText: () -> Void
    let canRestore: Bool
    let restoreAsDraft: () -> Void

    @State private var isHovered = false
    @State private var isCopied = false
    @State private var copyTask: Task<Void, Never>?

    private var hasText: Bool {
        !entry.text.allSatisfy(\.isWhitespace)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Button(action: toggleExpanded) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            .frame(width: 18, height: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: entry.title)
                                .font(ZDraftTheme.Typography.control)
                                .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                                .lineLimit(1)
                            Text(entry.closedAt, format: .dateTime.year().month().day().hour().minute())
                                .font(ZDraftTheme.Typography.helper)
                                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.title)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityHint(isExpanded ? "Collapse message contents" : "Expand message contents")

                if (isHovered || isExpanded || isCopied) && hasText {
                    HStack(spacing: 2) {
                        Button {
                            copyText()
                            triggerCopyFeedback()
                        } label: {
                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(ZDraftIconButtonStyle(
                            size: 24,
                            feedbackColor: isCopied ? ZDraftTheme.Palette.success : nil
                        ))
                        .help(isCopied ? "Copied" : "Copy archived message")
                        .accessibilityLabel("Copy archived message")

                        Button(action: restoreAsDraft) {
                            Image(systemName: "plus.square.on.square")
                        }
                        .buttonStyle(ZDraftIconButtonStyle(size: 24))
                        .disabled(!canRestore)
                        .help("Create new draft from this message")
                        .accessibilityLabel("Create new draft from this message")
                    }
                    .padding(.trailing, 10)
                }
            }

            if isExpanded {
                Text(verbatim: hasText ? entry.text : "No message text")
                    .textSelection(.enabled)
                    .font(ZDraftTheme.Typography.control)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 38)
                    .padding(.trailing, 12)
                    .padding(.bottom, 14)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact, style: .continuous)
                .fill(isHovered ? ZDraftTheme.Palette.accentSoft.opacity(0.65) : Color.clear)
        }
        .onHover { isHovered = $0 }
        .onDisappear { copyTask?.cancel() }
        .contextMenu {
            if hasText {
                Button {
                    copyText()
                    triggerCopyFeedback()
                } label: {
                    Label("Copy message", systemImage: "doc.on.doc")
                }
                Button(action: restoreAsDraft) {
                    Label("New draft from this", systemImage: "plus.square.on.square")
                }
                .disabled(!canRestore)
            }
        }
    }

    private func triggerCopyFeedback() {
        isCopied = true
        copyTask?.cancel()
        copyTask = Task {
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            isCopied = false
        }
    }
}
