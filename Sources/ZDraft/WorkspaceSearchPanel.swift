import SwiftUI

enum WorkspaceSearchMode: String {
    case quickSwitcher = "quick-switcher"
    case archiveHistory = "archive-history"

    var title: String {
        switch self {
        case .quickSwitcher: "Quick switcher"
        case .archiveHistory: "Archive History"
        }
    }

    var prompt: String {
        switch self {
        case .quickSwitcher: "Jump to session, message, or To Do…"
        case .archiveHistory: "Search archived messages…"
        }
    }
}

struct WorkspaceSearchPanel<Results: View, Footer: View>: View {
    let mode: WorkspaceSearchMode
    @Binding var query: String
    var isSearching = false
    var onSubmit: () -> Void = {}
    let onClose: () -> Void
    @ViewBuilder let results: Results
    @ViewBuilder let footer: Footer
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                searchBar
                Divider().overlay(ZDraftTheme.Palette.divider)
                results.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ZDraftTheme.Palette.surface)
                Divider().overlay(ZDraftTheme.Palette.divider)
                HStack(spacing: 14) { footer }
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
            }
            .frame(maxWidth: 600, maxHeight: 416)
            .background { SecondaryPanelBackground() }
            .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.paper, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ZDraftTheme.Radius.paper, style: .continuous)
                    .strokeBorder(ZDraftTheme.Palette.border)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(mode.title)
            .accessibilityIdentifier(mode.rawValue)
            .padding(.horizontal, 24)
            .padding(.top, 52)
            .padding(.bottom, 16)
        }
        .onExitCommand(perform: onClose)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ZDraftTheme.Palette.accent)
            TextField(mode.prompt, text: $query)
                .textFieldStyle(.plain)
                .font(ZDraftTheme.Typography.control)
                .focused($isSearchFocused)
                .onSubmit(onSubmit)
                .onExitCommand(perform: onClose)
                .accessibilityIdentifier("\(mode.rawValue)-search")
                .task {
                    // Let the field mount and the underlying editor yield its first responder.
                    await Task.yield()
                    if !Task.isCancelled { isSearchFocused = true }
                }
            if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching")
            }
            if !query.isEmpty {
                Button {
                    query = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .help("Clear search")
            }
            Button(action: onClose) {
                Text("ESC")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ZDraftTheme.Palette.textTertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(ZDraftTheme.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close \(mode.title)")
            .help("Close (Esc)")
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
    }
}

struct WorkspaceSearchEmptyState: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(ZDraftTheme.Typography.control)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            Text(detail)
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(ZDraftTheme.Palette.textTertiary)
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}
