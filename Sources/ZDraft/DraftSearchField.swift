import SwiftUI

struct DraftSearchField: View {
    @Binding var query: String
    let prompt: String
    let label: String
    let clearLabel: String
    var progressLabel: String?
    var focusTrigger: Int = 0
    var onExitWhenEmpty: (() -> Void)?

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(isFocused ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.textSecondary)
            TextField(prompt, text: $query)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .accessibilityLabel(label)
                .onExitCommand {
                    if !query.isEmpty {
                        query = ""
                    } else {
                        isFocused = false
                        onExitWhenEmpty?()
                    }
                }
            if let progressLabel {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(progressLabel)
            }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearLabel)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(ZDraftTheme.Palette.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact))
        .overlay {
            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact)
                .stroke(
                    isFocused ? ZDraftTheme.Palette.accentBorder : ZDraftTheme.Palette.border,
                    lineWidth: ZDraftTheme.Stroke.regular
                )
        }
        .onChange(of: focusTrigger) { _, _ in
            isFocused = true
        }
    }
}
