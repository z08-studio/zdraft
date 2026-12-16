import SwiftUI
import ZDraftCore

struct QuickSwitcherOverlay: View {
    @ObservedObject var viewModel: EditorViewModel
    let onSelect: (QuickSwitchItem) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var selectedID: String?

    var body: some View {
        let items = viewModel.quickSwitchItems(matching: query)
        WorkspaceSearchPanel(
            mode: .quickSwitcher, query: $query,
            onSubmit: { activateSelection(in: items) }, onClose: onClose
        ) {
            if items.isEmpty {
                WorkspaceSearchEmptyState(title: "No matching sessions or messages",
                                          detail: "Try another keyword or create a new session.")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { item in
                                QuickSwitcherRow(
                                    item: item,
                                    isSelected: effectiveSelectedID(in: items) == item.id,
                                    onHoverSelect: { selectedID = item.id },
                                    onSelect: { onSelect(item) }
                                )
                                .id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selectedID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        } footer: {
            Label("Navigate", systemImage: "arrow.up.arrow.down")
            Label("Open", systemImage: "return")
            Spacer()
            Text("\(items.count) result\(items.count == 1 ? "" : "s")")
                .monospacedDigit()
        }
        .onKeyPress(.downArrow) {
            moveSelection(in: items, by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(in: items, by: -1)
            return .handled
        }
        .onAppear { selectedID = items.first?.id }
        .onChange(of: query) { _, _ in
            selectedID = viewModel.quickSwitchItems(matching: query).first?.id
        }
    }

    private func effectiveSelectedID(in items: [QuickSwitchItem]) -> String? {
        if let selectedID, items.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return items.first?.id
    }

    private func moveSelection(in items: [QuickSwitchItem], by delta: Int) {
        guard !items.isEmpty else { return }
        let activeID = effectiveSelectedID(in: items)
        guard let index = items.firstIndex(where: { $0.id == activeID }) else {
            selectedID = items.first?.id
            return
        }
        let next = (index + delta + items.count) % items.count
        selectedID = items[next].id
    }

    private func activateSelection(in items: [QuickSwitchItem]) {
        guard let id = effectiveSelectedID(in: items),
              let item = items.first(where: { $0.id == id }) else { return }
        onSelect(item)
    }
}

private struct QuickSwitcherRow: View {
    let item: QuickSwitchItem
    let isSelected: Bool
    let onHoverSelect: () -> Void
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 9) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.isToDo || isSelected ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.textSecondary)
                    .frame(width: 18)

                Text(verbatim: item.title)
                    .font(ZDraftTheme.Typography.control)
                    .fontWeight(isSelected ? .medium : .regular)
                    .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(verbatim: item.subtitle)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(item.isToDo ? ZDraftTheme.Palette.accent : ZDraftTheme.Palette.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact, style: .continuous)
                    .fill(isSelected ? ZDraftTheme.Palette.accentSoft.opacity(0.65) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { onHoverSelect() }
        }
        .accessibilityLabel("\(item.title), \(item.subtitle)")
    }
}
