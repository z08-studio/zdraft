import SwiftUI
import ZDraftCore

struct AIProviderSettings: View {
    @ObservedObject var store: ProviderSettingsStore
    @State private var editor: ProviderDraft?
    @State private var selectionError: String?

    var body: some View {
        ScrollView {
            GroupBox {
                if let error = store.providerStorageError {
                    Text(error)
                    Button("Retry") { store.loadPersonalProvider() }
                } else {
                    connections
                    legacyConnections
                }
            } label: {
                HStack {
                    Text("Writing providers")
                    Spacer()
                    if store.providerStorageError == nil {
                        Menu {
                            ForEach(AIProviderKind.allCases) { kind in
                                Button(kind.title) { editor = ProviderDraft(kind: kind) }
                            }
                        } label: {
                            Label("Add Provider", systemImage: "plus")
                        }
                        .fixedSize()
                    }
                }
            }
            .padding(24)
        }
        .sheet(item: $editor) { draft in
            ProviderEditor(draft: draft, store: store)
        }
    }

    @ViewBuilder private var legacyConnections: some View {
        if !store.previous.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Previous settings on this Mac").font(.headline)
                Text("Choose the connections you want to keep. The original files stay on this Mac. Importing makes no network requests.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(store.previous) { item in
                    HStack {
                        Text(item.summary).lineLimit(3)
                        Spacer()
                        Button("Import") {
                            do { try store.importProfiles(item); selectionError = nil }
                            catch { selectionError = error.localizedDescription }
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    @ViewBuilder private var connections: some View {
        let profiles = store.providerProfiles
        VStack(alignment: .leading, spacing: 12) {
            if profiles.providers.isEmpty {
                Text("Add a provider and enter its API key to start writing.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(profiles.providers) { provider in
                    if provider.id != profiles.providers.first?.id { Divider() }
                    HStack(spacing: 12) {
                        Image(systemName: profiles.activeID == provider.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(profiles.activeID == provider.id ? ZDraftTheme.Palette.accent : .secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(provider.displayName).font(.headline)
                            Text(provider.model).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if profiles.activeID == provider.id {
                            Text("In use").font(.callout).foregroundStyle(.secondary)
                        } else {
                            Button("Use for writing") {
                                do { try store.selectProvider(provider.id); selectionError = nil }
                                catch { selectionError = error.localizedDescription }
                            }
                        }
                        Button("Edit…") { editor = ProviderDraft(provider: provider) }
                            .accessibilityLabel("Edit \(provider.displayName)")
                    }
                }
            }
            if let selectionError { Text(selectionError).foregroundStyle(ZDraftTheme.Palette.danger) }
        }
    }
}

private struct ProviderDraft: Identifiable, Equatable {
    let id: UUID
    let kind: AIProviderKind
    let isNew: Bool
    var name: String
    var address: String
    var model: String
    var key: String
    var workspace: String

    init(kind: AIProviderKind) {
        id = UUID()
        self.kind = kind
        isNew = true
        name = ""
        address = kind.baseURL
        model = kind.defaultModel
        key = ""
        workspace = ""
    }

    init(provider: PersonalAIProvider) {
        id = provider.id
        kind = provider.kind
        isNew = false
        name = provider.name
        address = provider.baseURL.absoluteString
        model = provider.model
        key = provider.apiKey
        workspace = provider.workspaceID ?? ""
    }

    func connection() throws -> PersonalAIProvider {
        try PersonalAIProvider(id: id, kind: kind, name: name, baseURL: address, model: model, apiKey: key,
                               workspaceID: workspace)
    }
}

private struct ProviderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ProviderSettingsStore
    @State private var draft: ProviderDraft
    @State private var revealKey = false
    @State private var confirmRemoval = false
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    @State private var message: String?
    @State private var succeeded = false

    init(draft: ProviderDraft, store: ProviderSettingsStore) {
        _draft = State(initialValue: draft)
        self.store = store
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(draft.isNew ? "Add \(draft.kind.title)" : "Edit \(draft.kind.title)")
                    .font(.title2.weight(.semibold))
                Spacer()
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 13) {
                if draft.kind == .custom {
                    GridRow {
                        Text("Name")
                        TextField("Optional name", text: $draft.name).accessibilityLabel("Provider name")
                    }
                    GridRow {
                        Text("Base URL")
                        TextField("https://example.com/v1", text: $draft.address).accessibilityLabel("API base URL")
                            .onChange(of: draft.address) { old, new in
                                // An edited endpoint must never silently inherit a saved credential.
                                if old != new, !draft.isNew,
                                   let saved = store.providerProfiles.providers.first(where: { $0.id == draft.id }),
                                   draft.key == saved.apiKey { draft.key = ""; revealKey = false }
                            }
                    }
                }
                GridRow {
                    Text("API key")
                    HStack(spacing: 7) {
                        Group {
                            if revealKey { TextField("Enter API key", text: $draft.key) }
                            else { SecureField("Enter API key", text: $draft.key) }
                        }
                        .accessibilityLabel("API key")
                        .privacySensitive()
                        Button {
                            revealKey.toggle()
                        } label: { Image(systemName: revealKey ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(revealKey ? "Hide API key" : "Show API key")
                        .help(revealKey ? "Hide API key" : "Show API key")
                    }
                }
                GridRow {
                    Text("Model")
                    TextField("Model ID", text: $draft.model).accessibilityLabel("Model ID")
                }
            }
            .textFieldStyle(.roundedBorder)
            if draft.kind != .custom {
                DisclosureGroup("More options") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Optional connection name", text: $draft.name).accessibilityLabel("Provider name")
                        if draft.kind == .claude {
                            TextField("Workspace ID for an unscoped key", text: $draft.workspace)
                                .accessibilityLabel("Workspace ID")
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 6)
                }
            }
            Text("Keys are saved as plain text in a file private to your macOS user account.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Test Connection") { test() }
                    .disabled(testing || (try? draft.connection()) == nil)
                if testing { ProgressView().controlSize(.small) }
                if let message {
                    Label(message, systemImage: succeeded ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(succeeded ? ZDraftTheme.Palette.success : ZDraftTheme.Palette.danger)
                }
            }
            Divider()
            HStack {
                if !draft.isNew {
                    Button("Remove…", role: .destructive) { confirmRemoval = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(store.providerProfiles.providers.isEmpty ? "Save and Use" : "Save") {
                    do { try store.saveProvider(draft.connection()); dismiss() }
                    catch { succeeded = false; message = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((try? draft.connection()) == nil)
            }
        }
        .padding(24)
        .frame(width: 470)
        .onChange(of: draft) { _, _ in stopTest(); message = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealKey = false }
        .onDisappear { stopTest(); revealKey = false }
        .alert("Remove this provider?", isPresented: $confirmRemoval) {
            Button("Remove", role: .destructive) {
                do { try store.removeProvider(draft.id); dismiss() }
                catch { succeeded = false; message = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes its active configuration. Files from earlier versions are kept separately.") }
    }

    private func stopTest() {
        testTask?.cancel()
        testTask = nil
        testing = false
    }

    private func test() {
        guard let provider = try? draft.connection() else { return }
        message = nil
        testing = true
        testTask = Task {
            let result: String
            let success: Bool
            do {
                try await provider.testConnection()
                result = "Connection successful."
                success = true
            } catch {
                result = (error as? PolishGenerationError)?.connectionTestMessage ?? "Connection failed. Check your settings."
                success = false
            }
            guard !Task.isCancelled else { return }
            testing = false
            succeeded = success
            message = result
        }
    }
}
