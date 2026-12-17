import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZDraftCore

struct WorkspaceTransferView: View {
    let transfer: WorkspaceTransfer
    let flushSettings: () -> Void

    @State private var operation: Operation?
    @State private var feedback: String?
    @State private var failed = false

    private enum Operation: Equatable {
        case export(URL), check(URL)
    }

    var body: some View {
        GroupBox("Import & Export") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Move drafts, archive history, snapshots, vocabulary, writing activity and settings to another Mac. The file is unencrypted. AI connections and API keys stay on this Mac.")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Export Data…", systemImage: "square.and.arrow.up", action: chooseDestination)
                    Button("Import Data…", systemImage: "square.and.arrow.down", action: chooseSource)
                    if let operation {
                        ProgressView().controlSize(.small)
                        Text(progressLabel(operation)).font(ZDraftTheme.Typography.helper)
                    }
                }
                .disabled(operation != nil || !transfer.database.isPersistent)
                if let feedback {
                    Label(feedback, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(failed ? ZDraftTheme.Palette.danger : ZDraftTheme.Palette.success)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: operation) {
            guard let operation else { return }
            await perform(operation)
        }
    }

    private func progressLabel(_ operation: Operation) -> String {
        switch operation {
        case .export: "Exporting…"
        case .check: "Checking file…"
        }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.workspaceArchive]
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        let date = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash))
        panel.nameFieldStringValue = "zDraft-\(date).zdraft"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        operation = .export(url)
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.workspaceArchive]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        operation = .check(url)
    }

    private func perform(_ operation: Operation) async {
        defer { self.operation = nil }
        feedback = nil
        failed = false
        do {
            switch operation {
            case .export(let destination):
                flushSettings()
                let archive = try transfer.capture()
                try await Task.detached(priority: .userInitiated) { try archive.write(to: destination) }.value
                feedback = "Exported \(destination.lastPathComponent)."
            case .check(let url):
                let archive = try await Task.detached(priority: .userInitiated) {
                    try WorkspaceArchive.read(from: url)
                }.value
                guard !Task.isCancelled, confirmReplacement(archive) else { return }
                flushSettings()
                try transfer.replace(with: archive)
            }
        } catch {
            failed = true
            feedback = error.localizedDescription
        }
    }

    private func confirmReplacement(_ archive: WorkspaceArchive) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Replace existing data?"
        alert.informativeText = """
        This export from \(archive.exportedAt.formatted()) contains \(archive.workspace.sessions.count.formatted()) sessions, \(archive.workspace.drafts.count.formatted()) open messages and \(archive.history.count.formatted()) archived messages.

        Importing permanently replaces your drafts, archive, snapshots, vocabulary, writing activity and settings on this Mac. Your AI connections stay in place. This cannot be undone.
        """
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Import & Replace").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

private extension UTType {
    // SwiftPM runs outside the app bundle, so its file panels need an extension-based type too.
    static let workspaceArchive = UTType(filenameExtension: "zdraft")
        ?? UTType(exportedAs: "com.bearwang.zdraft.workspace", conformingTo: .zip)
}
