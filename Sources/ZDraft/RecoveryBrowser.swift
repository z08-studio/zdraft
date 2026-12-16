import SwiftUI
import ZDraftCore

struct RecoveryBrowser: View {
    let store: DraftSnapshotStore
    @ObservedObject var editor: EditorViewModel
    let showEditor: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var query = ""
    @State private var copied = false
    @State private var failed = false

    var body: some View {
        let snapshots = store.loadSnapshots().reversed().filter {
            query.isEmpty || $0.text.localizedCaseInsensitiveContains(query)
        }
        let selected = snapshots.first { $0.id == selection } ?? snapshots.first
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Recovery snapshots").font(ZDraftTheme.Typography.pageTitle)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TextField("Search snapshots", text: $query)
                        .accessibilityLabel("Search recovery snapshots")
                        .textFieldStyle(.roundedBorder)
                        .padding(10)
                    Divider()
                    List(snapshots, selection: Binding(get: { selected?.id }, set: { selection = $0 })) { snapshot in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(snapshot.text.prefix(120)).lineLimit(1)
                            Text(snapshot.createdAt.formatted(date: .abbreviated, time: .standard))
                                .font(ZDraftTheme.Typography.helper)
                        }
                        .padding(.vertical, 4)
                        .tag(snapshot.id)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
                .frame(width: 235)
                Divider()
                if let selected {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(selected.reason.label).font(ZDraftTheme.Typography.controlStrong)
                        Text(selected.createdAt.formatted(date: .long, time: .standard))
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        Divider()
                        ScrollView {
                            Text(verbatim: selected.text)
                                .textSelection(.enabled)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(selected.id)
                    }
                    .padding(16)
                } else {
                    Text("No matching snapshots").frame(maxWidth: .infinity)
                }
            }
            .zDraftSurface()
            HStack {
                Text(failed ? "Couldn’t create a draft. You can still copy the text." :
                     editor.canCreateSourceDraft ? "Restoring creates a new draft and keeps the original." :
                     "This session is full. Copy the text or select another session.")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(failed ? ZDraftTheme.Palette.danger : ZDraftTheme.Palette.textSecondary)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    if let selected { copied = editor.copyPlainText(selected.text, announcement: "Snapshot copied") }
                }
                .disabled(selected == nil)
                Button("Restore as new draft") {
                    guard let selected else { return }
                    guard editor.createDraftFromSavedText(selected.text) != nil else { failed = true; return }
                    dismiss()
                    showEditor()
                }
                .disabled(selected == nil || !editor.canCreateSourceDraft)
            }
        }
        .padding(20)
        .frame(width: 730, height: 456)
        .background(ZDraftTheme.Palette.windowCanvas)
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
        .onChange(of: selected?.id) { _, _ in copied = false; failed = false }
    }
}

private extension DraftSnapshotReason {
    var label: String {
        switch self {
        case .beforePolish: "Before Polish"
        case .afterPolishAccept, .afterPolishApply: "After Polish"
        case .afterPolishUndo: "After undoing Polish"
        case .beforeClear: "Before clearing text"
        case .beforeLargeReplacement: "Before replacing text"
        }
    }
}
