import SwiftUI
import ZDraftCore

enum ProviderDisclosure {
    static let polish = "Polish uses two requests. Your AI provider receives the draft, writing preferences and matching vocabulary with aliases and notes. The first request can include earlier versions of this message, likely spellings and related excerpts from Archive History. The second sends the corrected draft, your choices and up to two archived style examples. Canceling a review stops the second request."
    static let translate = "Translate sends your draft and target language. Trying another version also sends the opening of the selected model translation. Your edits to that translation stay on this Mac."
}

struct PrivacySettings: View {
    @ObservedObject var editor: EditorViewModel
    @ObservedObject var providers: ProviderSettingsStore
    @ObservedObject var usage: UsageStatisticsStore
    let database: LocalDatabase?
    let vocabularyCount: Int
    let transfer: WorkspaceTransfer?
    let flushSettings: () -> Void
    let showEditor: () -> Void
    let open: (SettingsTab) -> Void

    @State private var memoryCount: Int?
    @State private var showsSnapshots = false
    @State private var pending: Cleanup?
    @State private var feedback: [Cleanup: String] = [:]
    @State private var failures: Set<Cleanup> = []

    private enum Cleanup: String {
        case memory = "Clear writing memory"
        case snapshots = "Delete recovery snapshots"
        case activity = "Reset writing activity"

        var explanation: String {
            switch self {
            case .memory:
                "This removes writing memory and learned terms from older versions. Saved Polish vocabulary and recovery snapshots are kept."
            case .snapshots:
                "This permanently deletes all recovery snapshots, including the old snapshot file if present. You won’t be able to restore these versions."
            case .activity:
                "This clears activity for all periods on this Mac, including the old statistics file. Recording starts again immediately. Your provider bills are unchanged."
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let transfer {
                    WorkspaceTransferView(transfer: transfer, flushSettings: flushSettings)
                }
                providerGroup
                GroupBox("On this Mac") {
                    VStack(alignment: .leading, spacing: 13) {
                        dataRow("Archive History", editor.archivedMessageCount.map {
                            "Read, copy or restore archived messages (\($0.formatted()))."
                        } ?? "Read, copy or restore archived messages.") {
                            Button("View archive…") { open(.archiveHistory) }
                        }
                        Divider()
                        dataRow("Polish vocabulary", "Review saved terms (\(vocabularyCount.formatted())) and their aliases in Polish.") {
                            Button("Manage vocabulary…") { open(.polish) }
                        }
                        Divider()
                        snapshotRow
                        if memoryCount != 0 {
                            Divider()
                            dataRow("Writing memory", memoryCount.map {
                                "\($0.formatted()) saved by older versions. No new records are added."
                            } ?? "Couldn’t read the writing memory stored by older versions.") {
                                Button("Clear memory…") { pending = .memory }
                                    .disabled(database == nil)
                            }
                        }
                        result(.memory)
                        Divider()
                        dataRow("Writing activity", "Local totals on this Mac. Resetting clears every period and starts recording again.") {
                            Button("Reset activity…") { pending = .activity }
                        }
                        result(.activity)
                    }
                }
                Text("Clearing these records keeps your drafts, archive, saved vocabulary and preferences.")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            }
            .padding(24)
        }
        .onAppear { memoryCount = try? database?.countWritingMemoryRecords() }
        .confirmationDialog(pending.map { $0.rawValue + " on this Mac?" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending) { item in
            Button(item.rawValue, role: .destructive) { clear(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.explanation + " Drafts, archive and preferences are kept.")
        }
        .sheet(isPresented: $showsSnapshots) {
            if let store = editor.draftSnapshotStore {
                RecoveryBrowser(store: store, editor: editor, showEditor: showEditor)
            }
        }
    }

    private var providerGroup: some View {
        GroupBox("What your AI provider receives") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(providers.personalProvider.map { "\($0.displayName) · \($0.model)" }
                          ?? "No AI provider selected", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(ZDraftTheme.Typography.controlStrong)
                    Spacer()
                    Button("AI Providers…") { open(.providers) }
                        .fixedSize()
                }
                Divider()
                Text(ProviderDisclosure.polish)
                Text(ProviderDisclosure.translate)
                Text("API keys are saved locally on this Mac and used to authenticate requests. Test Connection sends a sample prompt.")
            }
            .font(ZDraftTheme.Typography.helper)
            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var snapshotRow: some View {
        let store = editor.draftSnapshotStore
        let count = store?.loadSnapshots().count ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            dataRow("Recovery snapshots", "\(count.formatted()) saved · Up to \(DraftSnapshotStore.retainedCount) versions. Restore a copy without changing the original.") {
                Button("Browse…") { showsSnapshots = true }.disabled(count == 0)
                Button("Delete…") { pending = .snapshots }
                    .accessibilityLabel("Delete recovery snapshots")
                    .disabled(store == nil)
            }
            result(.snapshots)
        }
    }

    private func dataRow<Actions: View>(_ title: String, _ detail: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(ZDraftTheme.Typography.controlStrong)
                Text(detail)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8, content: actions).fixedSize()
        }
    }

    @ViewBuilder
    private func result(_ item: Cleanup) -> some View {
        let error = item == .activity ? usage.lastError : item == .snapshots ? editor.draftSnapshotStore?.lastError : nil
        if let text = error ?? feedback[item] {
            let failed = error != nil || failures.contains(item)
            Label(text, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(failed ? ZDraftTheme.Palette.danger : ZDraftTheme.Palette.success)
                .fixedSize(horizontal: false, vertical: true)
                .task(id: text) {
                    guard !failed else { return }
                    try? await Task.sleep(for: .seconds(4))
                    if !Task.isCancelled { feedback[item] = nil }
                }
        }
    }

    private func clear(_ item: Cleanup) {
        failures.remove(item)
        do {
            switch item {
            case .memory:
                guard let database else { throw LocalDatabaseError.unavailable }
                try database.clearWritingMemory()
                memoryCount = 0
                feedback[item] = "Writing memory cleared."
            case .snapshots:
                guard let store = editor.draftSnapshotStore else { throw LocalDatabaseError.unavailable }
                store.clear()
                if let error = store.lastError { throw LocalDatabaseError.operationFailed(error) }
                feedback[item] = "Recovery snapshots deleted."
            case .activity:
                usage.clear()
                if let error = usage.lastError { throw LocalDatabaseError.operationFailed(error) }
                feedback[item] = "Activity reset. Recording has restarted."
            }
        } catch {
            failures.insert(item)
            feedback[item] = error.localizedDescription
        }
    }
}
