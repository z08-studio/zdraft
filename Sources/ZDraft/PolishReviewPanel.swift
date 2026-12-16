import AppKit
import SwiftUI
import ZDraftCore

/// Both editors use the same choices, including when moving a draft between windows.
struct PolishReviewPanel: View {
    @ObservedObject var editor: EditorViewModel
    let session: PolishReviewSession
    var scrollState: DraftSessionScrollState?
    @FocusState private var editingID: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Review wording", systemImage: "text.magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { editor.cancelPolish() } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Cancel Polish (Esc)")
                .accessibilityLabel("Cancel Polish")
                .keyboardShortcut(.cancelAction)
            }
            if let warning = session.warning {
                Text(warning).foregroundStyle(ZDraftTheme.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if scrollState == nil {
                ScrollView { rows }.frame(maxHeight: 155)
            } else {
                rows
            }
            Divider()
            HStack {
                Button("Skip") { editor.confirmPolishReview(id: session.id, skip: true) }
                    .help("Keep the original wording for these choices and polish without saving corrections")
                Spacer(minLength: 4)
                Button("Confirm & Polish") { confirm() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.rows.allSatisfy(\.valid))
            }
        }
        .controlSize(.small)
        .font(.system(size: 12))
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
        .tint(ZDraftTheme.Palette.accent)
        .padding(12)
        .background(ZDraftTheme.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZDraftTheme.Palette.border))
        .background {
            if let scrollState { ReviewReveal(scrollState: scrollState) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("polish-review")
    }

    private func confirm() {
        guard session.rows.allSatisfy(\.valid) else { return }
        editor.confirmPolishReview(id: session.id)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(session.rows) { row in
                VStack(alignment: .leading, spacing: 5) {
                    preview(row)
                    HStack(spacing: 6) {
                        if row.selection == nil {
                            TextField(row.item.isPunctuation ? "Adjust punctuation" : "Correct term", text: Binding(
                                get: { row.custom },
                                set: { value in edit(row) { $0.custom = value } }
                            ))
                            .focused($editingID, equals: row.id)
                            .onSubmit { confirm() }
                            .onExitCommand { editor.cancelPolish() }
                            .accessibilityLabel("Replacement for \(row.item.original)")
                        } else {
                            Button {
                                edit(row) { $0.selection = row.changed ? row.item.original : row.item.choices[0] }
                            } label: {
                                Label(row.changed ? row.item.original : row.item.choices[0],
                                      systemImage: row.changed ? "arrow.uturn.backward" : "arrow.right")
                            }
                            .lineLimit(1)
                            .buttonStyle(.bordered)
                            .help(row.changed ? "Restore the original" : "Use this wording")
                            .accessibilityLabel(row.changed ? "Keep \(row.item.original)" : "Use \(row.item.choices[0])")
                        }
                        Menu {
                            Button("Keep “\(row.item.original)”") { edit(row) { $0.selection = row.item.original } }
                            ForEach(row.item.choices, id: \.self) { choice in
                                Button(choice) { edit(row) { $0.selection = choice } }
                            }
                            Divider()
                            Button("Custom…") {
                                edit(row) {
                                    if $0.custom.isEmpty { $0.custom = row.value }
                                    $0.selection = nil
                                }
                                editingID = row.id
                            }
                        } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel("More choices for \(row.item.original)")
                        Spacer(minLength: 0)
                        if row.changed && !row.item.isPunctuation {
                            Toggle("Remember", isOn: Binding(
                                get: { row.remember },
                                set: { value in edit(row) { $0.remember = value } }
                            ))
                            .toggleStyle(.checkbox)
                            .help("Save this correction in Polish vocabulary when you confirm")
                        } else if !row.changed {
                            Text("Keep original").foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        }
                    }
                    if !row.valid {
                        Text(row.item.isPunctuation ? "Change only punctuation or spaces." : "Enter a single name or term.")
                            .foregroundStyle(ZDraftTheme.Palette.danger)
                    }
                }
            }
        }
    }

    private func edit(_ row: PolishReviewSession.Row, change: (inout PolishReviewSession.Row) -> Void) {
        guard var current = editor.polishReview, current.id == session.id,
              let index = current.rows.firstIndex(where: { $0.id == row.id }) else { return }
        let old = current.rows[index].selection
        change(&current.rows[index])
        if old != current.rows[index].selection || !current.rows[index].changed {
            current.rows[index].remember = false
        }
        current.warning = nil
        editor.updatePolishReview(current)
    }

    private func preview(_ row: PolishReviewSession.Row) -> some View {
        let source = session.review.source.text
        var text = AttributedString()
        if let range = Range(row.item.range, in: source) {
            // Avoid showing a neighboring correction in its old form inside this preview.
            let left = session.rows.last { $0.id < row.id }
                .flatMap { Range($0.item.range, in: source)?.upperBound } ?? source.startIndex
            let right = session.rows.first { $0.id > row.id }
                .flatMap { Range($0.item.range, in: source)?.lowerBound } ?? source.endIndex
            let separators = "。，！？,!?\n"
            let prefix = source[left..<range.lowerBound].suffix(16)
                .split(omittingEmptySubsequences: false, whereSeparator: { separators.contains($0) }).last ?? ""
            let suffix = source[range.upperBound..<right].prefix(16).prefix { !separators.contains($0) }
            text += AttributedString(prefix)
            var term = AttributedString(row.value.isEmpty ? row.item.original : row.value)
            term.inlinePresentationIntent = .stronglyEmphasized
            term.foregroundColor = row.changed ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.warning
            text += term
            text += AttributedString(suffix)
        }
        return Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ReviewReveal: NSViewRepresentable {
    let scrollState: DraftSessionScrollState
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let view else { return }
            scrollState.requestReveal(view.bounds, in: view)
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
