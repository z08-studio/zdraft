import AppKit
import SwiftUI
import ZDraftCore

struct ShortcutSettingsView: View {
    @ObservedObject var configStore: ConfigStore
    @State private var draft: AppConfiguration
    @State private var systemShortcuts: [KeyboardShortcutConfiguration] = []
    @State private var recordingAction: ShortcutAction?
    @State private var savedActions: Set<ShortcutAction> = []
    @State private var failedActions: Set<ShortcutAction> = []

    init(configStore: ConfigStore) {
        self.configStore = configStore
        _draft = State(initialValue: configStore.configuration)
    }

    private var issues: [ShortcutAction: String] {
        ShortcutValidation.issues(in: draft, systemShortcuts: systemShortcuts)
    }
    private var changedActions: [ShortcutAction] {
        ShortcutAction.allCases.filter { draft[keyPath: $0.keyPath] != configStore.configuration[keyPath: $0.keyPath] }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if configStore.environment.isDevelopment {
                    Text("These settings apply to zdraft Dev.")
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                }
                Text("Switch to zdraft with Command-Tab or the Dock. Command-W closes a window; Command-M minimizes it.")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                group(
                    "Inside zdraft",
                    subtitle: "Available in the main writing window.",
                    actions: [.polish, .translate, .toggleToDo, .newMessage, .quickSwitcher, .nextMessage, .previousMessage, .resetWindow]
                )
                VStack(alignment: .leading, spacing: 10) {
                    Text("Changes save after validation. Standard app commands and enabled system shortcuts are reserved.")
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    if changedActions.isEmpty, let error = configStore.lastError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Restore all defaults") {
                            recordingAction = nil
                            var restored = draft
                            for action in ShortcutAction.allCases { restored[keyPath: action.keyPath] = action.defaultShortcut(in: configStore.environment) }
                            draft = restored
                        }
                        if !changedActions.isEmpty {
                            Button("Discard unsaved changes") {
                                recordingAction = nil
                                draft.preserveShortcuts(from: configStore.configuration)
                                savedActions = []
                                failedActions = []
                            }
                            if !failedActions.isEmpty {
                                Button("Retry save") { saveValidChanges() }
                            }
                        }
                        Spacer()
                    }
                }
            }
            .padding(24)
        }
        .onAppear { systemShortcuts = ShortcutValidation.enabledSystemShortcuts() }
        .onChange(of: draft) { _, _ in saveValidChanges() }
    }

    private func group(_ title: String, subtitle: String, actions: [ShortcutAction]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                Text(subtitle)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .padding(.bottom, 12)
                ForEach(actions) { action in
                    if action != actions.first { Divider().padding(.vertical, 10) }
                    shortcutRow(action)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title).font(ZDraftTheme.Typography.controlStrong)
        }
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let shortcut = draft[keyPath: action.keyPath]
        let defaultShortcut = action.defaultShortcut(in: configStore.environment)
        let changed = changedActions.contains(action)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(action.title)
                    .font(ZDraftTheme.Typography.control)
                    .frame(maxWidth: .infinity, alignment: .leading)
                KeyboardShortcutRecorder(
                    shortcut: Binding(get: { draft[keyPath: action.keyPath] }, set: { draft[keyPath: action.keyPath] = $0 }),
                    allowsInlineKeys: false,
                    recordingRequested: recordingAction == action,
                    onRecordingChange: { recording in
                        if recording { recordingAction = action }
                        else if recordingAction == action { recordingAction = nil }
                    },
                    accessibilityLabel: "\(action.title) shortcut",
                    accessibilityHelp: "Press Return or Space to record. Escape cancels; Tab moves focus."
                )
                .frame(width: 146, height: 28)
                Menu {
                    Button("Record shortcut") { recordingAction = action }
                    Button("Clear shortcut") { recordingAction = nil; draft[keyPath: action.keyPath] = .unassigned }
                    Divider()
                    Button("Restore default (\(defaultShortcut.displayString))") {
                        recordingAction = nil
                        draft[keyPath: action.keyPath] = defaultShortcut
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Options for \(action.title)")
                .accessibilityLabel("Options for \(action.title)")
            }
            if recordingAction == action {
                HStack {
                    Text("Press a shortcut. Escape cancels; Tab moves focus.")
                    Spacer()
                    Button("Cancel") { recordingAction = nil }
                }
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            } else if changed, let issue = issues[action] {
                rowMessage(issue, symbol: "exclamationmark.circle", color: ZDraftTheme.Palette.danger)
            } else if changed, failedActions.contains(action), let error = configStore.lastError {
                rowMessage(error, symbol: "exclamationmark.triangle", color: ZDraftTheme.Palette.danger)
            } else if !changed, let issue = issues[action] {
                rowMessage("Current shortcut: \(issue.replacingOccurrences(of: " — not saved", with: "")). Choose another key if it interferes with your workflow.", symbol: "info.circle", color: ZDraftTheme.Palette.textSecondary)
            } else if !shortcut.isAssigned {
                Text("Not assigned · The action remains available in the app.")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            } else if savedActions.contains(action) {
                rowMessage("Saved", symbol: "checkmark", color: ZDraftTheme.Palette.success)
            }
        }
    }

    private func rowMessage(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(ZDraftTheme.Typography.helper)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func saveValidChanges() {
        let changed = changedActions
        guard !changed.isEmpty else { return }
        systemShortcuts = ShortcutValidation.enabledSystemShortcuts()
        guard !changed.contains(where: { issues[$0] != nil }) else {
            savedActions = []
            failedActions = []
            return
        }
        let didSave = configStore.saveShortcuts(from: draft)
        savedActions = didSave ? Set(changed) : []
        failedActions = didSave ? [] : Set(changed)
    }

}
