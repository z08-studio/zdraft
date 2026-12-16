import SwiftUI
import ZDraftCore

struct WritingWindowView: View {
    @ObservedObject var viewModel: EditorViewModel
    let draftID: UUID
    let documentState: DraftDocumentState
    @ObservedObject var writingState: WritingWindowState
    let openProviderSettings: () -> Void
    @State private var isSourceFocused = true
    @State private var isCopyFeedbackVisible = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if geometry.size.width < WritingDocumentLayout.minimumTwoColumnWidth, writingState.mode == .translation {
                        Picker("Document", selection: $writingState.showsSecondaryPane) {
                            Text("Source").tag(false)
                            Text("Translation").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
                        .padding(10)
                    }
                    DraftDocumentEditor(
                        viewModel: viewModel, isSourceFocused: $isSourceFocused,
                        sourcePlaceholder: "Type in any language", documentState: documentState,
                        writingMode: writingState.mode, showsSecondaryPane: writingState.showsSecondaryPane,
                        draftID: draftID
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let review = viewModel.polishReview {
                PolishReviewPanel(editor: viewModel, session: review)
                    .id(review.id)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
            }
            footer
                .background { SecondaryPanelBackground() }
        }
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
        .zDraftPaper()
        .padding([.horizontal, .bottom], WritingDocumentLayout.paperInset)
        .background { WorkspaceBackdrop() }
        .tint(ZDraftTheme.Palette.accent)
        .onChange(of: viewModel.isTranslationVisible) { _, visible in
            writingState.mode = visible ? .translation : .source
        }
        .onChange(of: viewModel.isLoading) { _, loading in
            // Menu and keyboard actions must reveal requests started outside the toolbar.
            if loading {
                writingState.mode = .translation
                writingState.showsSecondaryPane = true
            }
        }
        .onChange(of: viewModel.isPolishingInput) { _, polishing in
            if polishing {
                writingState.mode = .source
                isSourceFocused = true
            }
        }
        .onChange(of: viewModel.draftCopyFeedbackTrigger) { _, _ in
            isCopyFeedbackVisible = true
            copyFeedbackTask?.cancel()
            copyFeedbackTask = Task {
                do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                isCopyFeedbackVisible = false
            }
        }
        .onDisappear { copyFeedbackTask?.cancel() }
    }

    private var detailedPolishMessage: String? {
        guard !viewModel.isPolishingInput, let message = viewModel.polishStatusMessage,
              viewModel.polishStatusTone == .warning || viewModel.canRetryPolish || message.count > 64 else { return nil }
        return message
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message = viewModel.writingAccessMessage {
                HStack {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open Settings", action: openProviderSettings)
                        .buttonStyle(ZDraftIconButtonStyle(size: 24, isLabeled: true))
                }
            }
            if let error = viewModel.draftStorageError {
                Text(error).foregroundStyle(ZDraftTheme.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = detailedPolishMessage {
                HStack(alignment: .firstTextBaseline) {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    if viewModel.canRetryPolish {
                        Button("Retry") { viewModel.polishInput() }
                            .buttonStyle(ZDraftIconButtonStyle(size: 22, isLabeled: true))
                    }
                }
            }
            if writingState.mode == .translation, viewModel.canRestorePreviousTranslation {
                Button(viewModel.isPreviousTranslationRestored ? "Redo regenerate" : "Undo regenerate") {
                    viewModel.restorePreviousTranslation()
                }
                .buttonStyle(ZDraftIconButtonStyle(size: 24, isLabeled: true))
                .disabled(viewModel.isLoading)
                .accessibilityIdentifier("writing-restore-translation")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    polishFeedback.fixedSize()
                    Spacer(minLength: 12)
                    metadata.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    polishFeedback
                    HStack { Spacer(); metadata }
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
        .padding(.horizontal, 24).padding(.vertical, 10)
    }

    private var polishFeedback: some View {
        HStack(spacing: 8) {
            if viewModel.isPolishingInput {
                ProgressView().controlSize(.small)
                Text("Polishing…")
                Button("Cancel") { viewModel.cancelPolish() }
                    .buttonStyle(ZDraftIconButtonStyle(size: 22, isLabeled: true))
            } else {
                if viewModel.draftStorageError == nil {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                    Text(detailedPolishMessage == nil ? (viewModel.polishStatusMessage ?? "Saved") : "Saved")
                }
                if viewModel.canUndoAppliedPolish {
                    Button("Undo polish") { viewModel.undoAppliedPolish() }
                        .buttonStyle(ZDraftIconButtonStyle(size: 22, isLabeled: true))
                        .accessibilityIdentifier("writing-undo-polish")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var metadata: some View {
        HStack(spacing: 12) {
            Text("\(viewModel.inputText.count.formatted()) characters").monospacedDigit()
            Button { viewModel.copyDraft() } label: {
                Label(
                    isCopyFeedbackVisible ? "Copied" : "Copy",
                    systemImage: isCopyFeedbackVisible ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(ZDraftIconButtonStyle(
                size: 24,
                feedbackColor: isCopyFeedbackVisible ? ZDraftTheme.Palette.success : nil,
                isLabeled: true
            ))
            .disabled(viewModel.inputText.isEmpty)
            .help("Copy message")
            .accessibilityLabel("Copy message")
        }
    }
}

struct WritingWindowTitleView: View {
    @ObservedObject var state: WritingWindowState
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onBack) { Image(systemName: "arrow.left") }
                .buttonStyle(ZDraftIconButtonStyle(size: 28))
                .zDraftGlassControl(radius: 14)
                .help("Back to session")
                .accessibilityLabel("Back to session")
                .accessibilityIdentifier("writing-back")
            Text(state.sessionTitle)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1).truncationMode(.tail)
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct WritingWindowActionsView: View {
    @ObservedObject var viewModel: EditorViewModel
    @ObservedObject var state: WritingWindowState

    private var isCurrentDraftToDo: Bool {
        guard let id = viewModel.selectedSourceDraftID else { return false }
        return viewModel.sourceDrafts.first(where: { $0.id == id })?.isToDo == true
    }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                viewModel.toggleSelectedDraftToDo()
            } label: {
                Image(systemName: isCurrentDraftToDo ? "flag.fill" : "flag")
            }
            .buttonStyle(WritingToolbarButtonStyle(isEmphasized: isCurrentDraftToDo, isIconOnly: true))
            .disabled(viewModel.selectedSourceDraftID == nil)
            .help(isCurrentDraftToDo ? "Mark as Done" : "Mark as To Do")
            .accessibilityLabel(isCurrentDraftToDo ? "Mark as Done" : "Mark as To Do")
            .accessibilityIdentifier("writing-toggle-todo")

            Button {
                state.mode = .source
                viewModel.polishInput()
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isPolishingInput {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "wand.and.stars")
                    }
                    Text("Polish")
                }
            }
            .buttonStyle(WritingToolbarButtonStyle(isEmphasized: viewModel.isPolishingInput))
            .disabled(!viewModel.hasDraftContent || viewModel.polishInProgress)
            .accessibilityIdentifier("writing-polish")

            Button {
                state.mode = .translation
                state.showsSecondaryPane = true
                viewModel.showTranslation()
            } label: { Label("Translate", systemImage: "translate") }
            .buttonStyle(WritingToolbarButtonStyle(isEmphasized: state.mode == .translation))
            .disabled(!viewModel.hasDraftContent)
            .accessibilityIdentifier("writing-translate")
        }
        .labelStyle(.titleAndIcon)
        .padding(3)
        .zDraftGlassControl(radius: 18)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
    }
}

private struct WritingToolbarButtonStyle: ButtonStyle {
    var isEmphasized = false
    var isIconOnly = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(
                isEmphasized || isHovered
                    ? ZDraftTheme.Palette.accent
                    : ZDraftTheme.Palette.textPrimary
            )
            .padding(.horizontal, isIconOnly ? 0 : 10)
            .frame(minWidth: isIconOnly ? 30 : nil, minHeight: 30, maxHeight: 30)
            .background {
                Capsule()
                    .fill(isEmphasized || configuration.isPressed
                          ? ZDraftTheme.Palette.accentSoft
                          : isHovered ? ZDraftTheme.Palette.surfaceSubtle : .clear)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovered = $0 }
    }
}
