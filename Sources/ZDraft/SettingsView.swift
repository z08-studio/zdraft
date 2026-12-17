import AppKit
import Combine
import ZDraftCore
import SwiftUI

@MainActor
final class SettingsNavigationStore: ObservableObject {
    @Published var selectedTab: SettingsTab
    @Published var usagePeriod: UsagePeriod = .thisMonth

    init(selectedTab: SettingsTab = .general) { self.selectedTab = selectedTab }


    func showUsage(_ period: UsagePeriod) {
        usagePeriod = period
        selectedTab = .analytics
    }
}

struct SettingsView: View {
    private static let feedbackURL = BuildInformation.repositoryURL.appending(path: "issues")
    private static let websiteURL = URL(string: "https://zdraft.app")!

    @Environment(\.openURL) private var openURL
    private var materials = PanelMaterials()
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var usageStatisticsStore: UsageStatisticsStore
    let editorViewModel: EditorViewModel
    @ObservedObject var providerSettings: ProviderSettingsStore
    let localDatabase: LocalDatabase?
    let transfer: WorkspaceTransfer?
    @ObservedObject private var updates: ApplicationUpdater
    let showEditor: () -> Void

    @State private var draft: AppConfiguration
    @ObservedObject private var navigation: SettingsNavigationStore
    private var selectedTab: SettingsTab {
        get { navigation.selectedTab }
        nonmutating set { navigation.selectedTab = newValue }
    }
    @State private var didSave = false
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var saveFeedbackTask: Task<Void, Never>?
    @State private var updateCheckTask: Task<Void, Never>?
    @State private var updateCheckState: UpdateCheckState = .idle
    @State private var newVocabularyTerm = ""
    @State private var newVocabularyAliases = ""

    init(
        configStore: ConfigStore,
        usageStatisticsStore: UsageStatisticsStore,
        editorViewModel: EditorViewModel,
        providerSettings: ProviderSettingsStore = ProviderSettingsStore(),
        initialTab: SettingsTab = .general,
        navigation: SettingsNavigationStore? = nil,
        localDatabase: LocalDatabase? = nil,
        updates: ApplicationUpdater = ApplicationUpdater(),
        transfer: WorkspaceTransfer? = nil,
        showEditor: @escaping () -> Void = {}
    ) {
        self.configStore = configStore
        self.usageStatisticsStore = usageStatisticsStore
        self.editorViewModel = editorViewModel
        self.providerSettings = providerSettings
        self.localDatabase = localDatabase
        self.transfer = transfer
        self.updates = updates
        self.showEditor = showEditor
        _draft = State(initialValue: configStore.configuration)
        _navigation = ObservedObject(wrappedValue: navigation ?? SettingsNavigationStore(selectedTab: initialTab))
    }

    var body: some View {
        HStack(spacing: 0) {
            tabRail
                .frame(width: 214)

            VStack(spacing: 0) {
                pageHeader

                Divider()
                    .overlay(ZDraftTheme.Palette.divider)

                selectedTabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background { SecondaryPanelBackground() }
            .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.paper, style: .continuous))
            .padding([.trailing, .bottom], 12)
        }
        .frame(minWidth: 840, minHeight: 560)
        .background { WorkspaceBackdrop() }
        .font(ZDraftTheme.Typography.control)
        .foregroundStyle(ZDraftTheme.Palette.textPrimary)
        .tint(ZDraftTheme.Palette.accent)
        .groupBoxStyle(ZDraftGroupBoxStyle())
        .onChange(of: draft) { previous, current in
            if previous.panelSizePreference != current.panelSizePreference {
                saveDraftImmediately()
            } else {
                scheduleAutoSave()
            }
        }
        .onReceive(
            configStore.$configuration
                .map(\.panelSizePreference)
                .removeDuplicates()
        ) { preference in
            if draft.panelSizePreference != preference {
                draft.panelSizePreference = preference
            }
        }
        .onReceive(configStore.$configuration.map(\.translationTargetLanguage).removeDuplicates()) { language in
            if draft.translationTargetLanguage != language { draft.translationTargetLanguage = language }
        }
        .onReceive(configStore.$configuration.map(\.polishVocabulary).removeDuplicates()) { vocabulary in
            if draft.polishVocabulary != vocabulary { draft.polishVocabulary = vocabulary }
        }
        .onDisappear {
            let hadPendingSave = autoSaveTask != nil
            autoSaveTask?.cancel()
            if hadPendingSave {
                saveDraftImmediately()
            }
            saveFeedbackTask?.cancel()
            updateCheckTask?.cancel()
        }
    }

    private var tabRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZDraftBrandMark(size: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Settings")
                        .font(ZDraftTheme.Typography.controlStrong)
                    Text(ApplicationEnvironment.current.displayName)
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 20)

            navigationSection("PREFERENCES", tabs: SettingsTab.preferenceTabs)
            navigationSection("WRITING", tabs: SettingsTab.writingTabs)
                .padding(.top, 14)
            navigationSection("DATA & PRIVACY", tabs: SettingsTab.dataTabs)
                .padding(.top, 14)

            Spacer()

            tabButton(.about)
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
        }
    }

    private func navigationSection(_ title: String, tabs: [SettingsTab]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                .padding(.horizontal, 18)
            VStack(spacing: 2) {
                ForEach(tabs) { tab in tabButton(tab) }
            }
            .padding(.horizontal, 10)
        }
    }

    private func tabButton(_ tab: SettingsTab) -> some View {
        Button { selectedTab = tab } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(
                        selectedTab == tab
                            ? ZDraftTheme.Palette.accent
                            : ZDraftTheme.Palette.textSecondary
                    )
                    .frame(width: 20)
                Text(tab.label)
                    .font(ZDraftTheme.Typography.controlStrong)
                Spacer()
                if showsStatusIndicator(for: tab) {
                    Circle()
                        .fill(ZDraftTheme.Palette.accent)
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(
                selectedTab == tab
                    ? ZDraftTheme.Palette.textPrimary
                    : ZDraftTheme.Palette.textSecondary
            )
            .padding(.horizontal, 10)
            .frame(height: 36)
        }
        .buttonStyle(SettingsNavigationButtonStyle(isSelected: selectedTab == tab))
        // Keep the system focus ring from lingering on Appearance after another tab is selected.
        .focusEffectDisabled()
        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
    }

    private func showsStatusIndicator(for tab: SettingsTab) -> Bool {
        switch tab {
        case .about:
            return updates.prepared != nil || updateCheckState.hasAvailableUpdate
        default:
            return false
        }
    }

    private var pageHeader: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(selectedTab.label)
                    .font(ZDraftTheme.Typography.pageTitle)
                    .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                Text(selectedTab.subtitle)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            }

            Spacer()

            if selectedTab.showsSaveStatus {
                saveStatus
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 72)
        .background(ZDraftTheme.Palette.surface)
    }

    @ViewBuilder
    private var saveStatus: some View {
        if let error = configStore.lastError {
            Label("Not saved", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(ZDraftTheme.Palette.danger)
                .help(error)
        } else if autoSaveTask != nil {
            Label("Saving…", systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
        } else if didSave {
            Label("Saved", systemImage: "checkmark.circle.fill")
                .foregroundStyle(ZDraftTheme.Palette.success)
        }
    }

    @ViewBuilder
    private var selectedTabContent: some View {
        switch selectedTab {
        case .general:
            generalPage
        case .translate:
            translatePage
        case .polish:
            polishPage
        case .providers:
            AIProviderSettings(store: providerSettings)
        case .analytics:
            UsageView(statisticsStore: usageStatisticsStore, period: $navigation.usagePeriod) {
                selectedTab = .privacy
            }
        case .archiveHistory:
            archiveHistoryPage
        case .shortcuts:
            ShortcutSettingsView(configStore: configStore)
        case .privacy:
            PrivacySettings(editor: editorViewModel, providers: providerSettings, usage: usageStatisticsStore,
                            database: localDatabase, vocabularyCount: draft.polishVocabulary.count,
                            transfer: transfer, flushSettings: {
                                if autoSaveTask != nil { saveDraftImmediately() }
                            }, showEditor: showEditor) {
                selectedTab = $0
            }
        case .about:
            aboutPage
        }
    }

    private var generalPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Appearance") {
                    VStack(alignment: .leading, spacing: 10) {
                        settingsRow("Mode") {
                            Picker("Appearance mode", selection: Binding(
                                get: { configStore.configuration.appearanceMode },
                                set: { saveDraftImmediately(appearanceMode: $0) }
                            )) {
                                ForEach(AppAppearanceMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 330, alignment: .leading)
                            .help("System follows the current macOS light or dark appearance automatically.")
                        }

                        settingsRow("Panels") {
                            if materials.available {
                                Picker("Panel style", selection: Binding(
                                    get: { configStore.configuration.translucentPanels },
                                    set: { saveDraftImmediately(translucentPanels: $0) }
                                )) {
                                    Text("Glass").tag(true)
                                    Text("Solid").tag(false)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(maxWidth: 330, alignment: .leading)
                                .accessibilityIdentifier("settings-panel-style")
                            } else {
                                Text("Solid · Set by macOS Accessibility")
                                    .font(ZDraftTheme.Typography.buttonLabel)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                GroupBox("To Do") {
                    Toggle("Show To Do messages first in each session", isOn: Binding(
                        get: { configStore.configuration.showToDosFirst },
                        set: { saveDraftImmediately(showToDosFirst: $0) }
                    ))
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("settings-show-to-dos-first")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }

                GroupBox("Main window") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Remembers the screen and position you last used. If that screen is disconnected, the window opens on an available screen.")
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        Divider()
                        settingsRow("Width") {
                            percentageSlider(
                                value: panelWidthPercentageBinding,
                                minimumValue: Double(PanelPresentation.minimumWidthPercentage)
                            )
                        }
                        Divider()
                        settingsRow("Height") {
                            percentageSlider(
                                value: panelHeightPercentageBinding,
                                minimumValue: Double(PanelPresentation.minimumHeightPercentage)
                            )
                        }
                        HStack(alignment: .center, spacing: 12) {
                            Text("Percentages use the available area of the main window’s display.")
                                .font(ZDraftTheme.Typography.helper)
                                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            Spacer(minLength: 8)
                            Button("Restore default size") {
                                draft.panelSizePreference = PanelPresentation.defaultSizePreference
                            }
                            .controlSize(.small)
                            .disabled(draft.panelSizePreference == PanelPresentation.defaultSizePreference)
                        }
                    }
                    .padding(.vertical, 4)
                }

                GroupBox("Menu bar") {
                    VStack(alignment: .leading, spacing: 8) {
                        settingsRow("Writing activity") {
                            Picker("Menu bar activity summary", selection: $draft.menuBarUsageSummary) {
                                ForEach(MenuBarUsageSummary.allCases) { summary in
                                    Text(summary.label).tag(summary)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 220)
                        }
                        Text("Show polish and translation counts when you right-click the menu bar icon.")
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
    }

    private var polishPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                polishVocabularyGroup

                GroupBox("Writing preferences") {
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $draft.writingPreferences)
                            .frame(minHeight: 120)
                            .accessibilityLabel("Polish writing preferences")
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(ZDraftTheme.Palette.surfaceRaised)
                            .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact))
                        Text("For example: “Use natural, concise paragraphs.” These preferences apply only to Polish.")
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        if draft.writingPreferences.contains("sk-or-v1-") {
                            Text("Move the API key from writing preferences to Settings → AI Providers before saving.")
                                .font(ZDraftTheme.Typography.helper)
                                .foregroundStyle(ZDraftTheme.Palette.danger)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Text("Polish checks meaning and punctuation, then rewrites your message. Both steps can send relevant excerpts from your local writing history to your AI provider. Undo restores the original message.")
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("What is sent to Polish?") {
                    Text(ProviderDisclosure.polish)
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .padding(.top, 6)
                }
            }
            .padding(24)
        }
    }

    private var polishVocabularyGroup: some View {
        GroupBox("Vocabulary") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Review uncertain wording when you click Polish. Choose Remember to save a name or term here.")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField("Correct term (e.g. zDraft, Bear Wang)", text: $newVocabularyTerm)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(appendNewVocabularyTerm)

                    TextField("Common mishearings, comma-separated (optional)", text: $newVocabularyAliases)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(appendNewVocabularyTerm)

                    Button("Add") {
                        appendNewVocabularyTerm()
                    }
                    .disabled(newVocabularyTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !draft.polishVocabulary.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(draft.polishVocabulary) { entry in
                            PolishVocabularyEntryRow(
                                entry: entry,
                                onUpdate: { term, aliasesText in
                                    updateVocabularyEntry(id: entry.id, term: term, aliasesText: aliasesText)
                                },
                                onDelete: {
                                    draft.polishVocabulary.removeAll { $0.id == entry.id }
                                }
                            )
                        }
                    }
                }

                if PolishVocabularyEntry.containsCredential(draft.polishVocabulary) {
                    Text("Move the API key from Polish vocabulary to Settings → AI Providers before saving.")
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(ZDraftTheme.Palette.danger)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func appendNewVocabularyTerm() {
        let term = newVocabularyTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let aliases = PolishVocabularyEntry.parseAliases(newVocabularyAliases)
        draft.polishVocabulary = PolishVocabularyEntry.sanitized(
            draft.polishVocabulary + [PolishVocabularyEntry(term: term, aliases: aliases)]
        )
        newVocabularyTerm = ""
        newVocabularyAliases = ""
    }

    private func updateVocabularyEntry(id: UUID, term: String, aliasesText: String) {
        guard let index = draft.polishVocabulary.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft.polishVocabulary[index] = PolishVocabularyEntry(
            id: id,
            term: trimmed,
            aliases: PolishVocabularyEntry.parseAliases(aliasesText),
            note: draft.polishVocabulary[index].note
        )
    }

    private var translatePage: some View {
        ScrollView {
            translationGroup
                .padding(24)
        }
    }

    private var archiveHistoryPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { selectedTab = .privacy } label: {
                Label("Privacy & data", systemImage: "chevron.left")
            }
            .buttonStyle(.link)
            ArchiveHistoryView(viewModel: editorViewModel, showsHeader: false)
        }
        .padding(24)
    }

    private var aboutPage: some View {
        ScrollView {
            aboutGroup
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
                .padding(24)
        }
    }

    private var translationGroup: some View {
        GroupBox("Translation") {
            VStack(alignment: .leading, spacing: 14) {
                settingsRow("Target language") {
                    Picker("Target language", selection: $draft.translationTargetLanguage) {
                        ForEach(TranslationLanguage.allCases) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }
                Divider()
                settingsRow("After translation") {
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle(
                            "Automatically copy translation to the clipboard",
                            isOn: $draft.copyGeneratedResultToClipboard
                        )
                        .toggleStyle(.switch)
                        Text("A completed translation replaces the clipboard. Turn this off to copy results manually.")
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    }
                }
                Text(ProviderDisclosure.translate)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            }
            .padding(.vertical, 4)
        }
    }

    private var aboutGroup: some View {
        let build = BuildInformation()
        return VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 18) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable().frame(width: 80, height: 80)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(ApplicationEnvironment.current.displayName)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                    Text("Your next draft. Right at hand.")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(build.version == build.buildNumber
                         ? "Version \(build.version)" : "Version \(build.version) (build \(build.buildNumber))")
                        .font(ZDraftTheme.Typography.metadata)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, 8)

            aboutFeedback

            VStack(alignment: .leading, spacing: 16) {
                Link(destination: Self.websiteURL) {
                    HStack(spacing: 12) {
                        Image(systemName: "globe")
                            .font(.system(size: 20))
                            .foregroundStyle(ZDraftTheme.Palette.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Official website")
                                .font(ZDraftTheme.Typography.helper)
                                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            Text("zdraft.app")
                                .font(ZDraftTheme.Typography.controlStrong)
                                .foregroundStyle(ZDraftTheme.Palette.accent)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Visit zdraft.app, the official website")
                .accessibilityIdentifier("about-website")

                Divider().overlay(ZDraftTheme.Palette.divider)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("Software updates")
                            .font(ZDraftTheme.Typography.controlStrong)
                        Spacer()
                        if updates.isEnabled {
                            Button(updates.actionTitle, action: updates.performAction)
                                .disabled(!updates.canPerformAction)
                        } else {
                            if updateCheckState.hasAvailableUpdate {
                                Button("View update") { openURL(ApplicationUpdateChecker.updatePageURL) }
                            }
                            Button(updateCheckState.isChecking ? "Checking…" : "Check for Updates") {
                                checkForUpdates(currentVersion: build.version)
                            }
                            .disabled(updateCheckState.isChecking)
                        }
                    }
                    if updates.isEnabled {
                        if let prepared = updates.prepared {
                            Text("zDraft \(prepared.version) is ready. It will install when you quit.")
                                .font(ZDraftTheme.Typography.helper)
                                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        }
                        Toggle("Check for updates daily", isOn: Binding(
                            get: { updates.automaticChecks }, set: updates.setAutomaticChecks
                        ))
                        Toggle("Download updates and install them when I quit", isOn: Binding(
                            get: { updates.automaticDownloads }, set: updates.setAutomaticDownloads
                        ))
                        .disabled(!updates.automaticChecks)
                    } else {
                        Text(updateCheckState.message)
                            .font(ZDraftTheme.Typography.helper)
                            .foregroundStyle(updateCheckState.isFailure ? ZDraftTheme.Palette.danger : ZDraftTheme.Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(18)
            .zDraftSurface()

            Button("Privacy & data") { selectedTab = .privacy }
                .buttonStyle(.link)
                .font(ZDraftTheme.Typography.helper)
        }
    }

    private var aboutFeedback: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(ZDraftTheme.Palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Help shape zDraft")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Found a bug or have an idea? We'd love to hear it.")
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 12) {
                Link(destination: Self.feedbackURL) {
                    HStack(spacing: 8) {
                        Text("Send feedback")
                        Image(systemName: "arrow.up.right")
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("about-feedback")
                Text("Opens GitHub Issues")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.surface, style: .continuous)
                .fill(ZDraftTheme.Palette.accentSoft)
        }
        .overlay {
            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.surface, style: .continuous)
                .stroke(ZDraftTheme.Palette.accentBorder, lineWidth: ZDraftTheme.Stroke.regular)
        }
    }

    private func checkForUpdates(currentVersion: String) {
        updateCheckTask?.cancel()
        updateCheckState = .checking
        updateCheckTask = Task {
            do {
                let result = try await ApplicationUpdateChecker.check(currentVersion: currentVersion)
                guard !Task.isCancelled else { return }
                switch result {
                case .upToDate(let version):
                    updateCheckState = .upToDate(version)
                case .updateAvailable(_, let latestVersion):
                    updateCheckState = .available(latestVersion)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                updateCheckState = .failed(error.localizedDescription)
            }
        }
    }

    private func settingsRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(ZDraftTheme.Typography.buttonLabel)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                .frame(width: 120, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func percentageSlider(
        value: Binding<Double>,
        minimumValue: Double
    ) -> some View {
        let supportedValue = Binding(
            get: {
                PercentageSliderScale.clampedValue(
                    value.wrappedValue,
                    minimumValue: minimumValue
                )
            },
            set: {
                value.wrappedValue = PercentageSliderScale.clampedValue(
                    $0.rounded(),
                    minimumValue: minimumValue
                )
            }
        )

        return HStack(spacing: 12) {
            Slider(value: supportedValue, in: PercentageSliderScale.range)
            EditablePercentageField(value: supportedValue, minimumValue: minimumValue)
        }
    }

    private var panelWidthPercentageBinding: Binding<Double> {
        Binding(
            get: { Double(draft.panelSizePreference.widthPercentage) },
            set: { draft.panelSizePreference.widthPercentage = Int($0.rounded()) }
        )
    }
    private var panelHeightPercentageBinding: Binding<Double> {
        Binding(
            get: { Double(draft.panelSizePreference.heightPercentage) },
            set: { draft.panelSizePreference.heightPercentage = Int($0.rounded()) }
        )
    }
    private func scheduleAutoSave() {
        autoSaveTask?.cancel()
        saveFeedbackTask?.cancel()
        didSave = false
        autoSaveTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            autoSaveTask = nil
            saveDraftImmediately()
        }
    }

    private func saveDraftImmediately(appearanceMode: AppAppearanceMode? = nil,
                                      translucentPanels: Bool? = nil, showToDosFirst: Bool? = nil) {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        saveFeedbackTask?.cancel()
        didSave = false

        var next = draft
        next.appearanceMode = appearanceMode ?? configStore.configuration.appearanceMode
        next.translucentPanels = translucentPanels ?? configStore.configuration.translucentPanels
        next.showToDosFirst = showToDosFirst ?? configStore.configuration.showToDosFirst
        // Editor preferences may change while Settings stays open.
        next.mainWindowFloatsAboveOthers = configStore.configuration.mainWindowFloatsAboveOthers
        next.sessionSidebarWidth = configStore.configuration.sessionSidebarWidth
        next.isSessionSidebarCollapsed = configStore.configuration.isSessionSidebarCollapsed
        next.editorZoomPercentage = configStore.configuration.editorZoomPercentage
        // A recorder transaction can finish while this page has a pending autosave.
        next.preserveShortcuts(from: configStore.configuration)
        guard configStore.save(next) else { return }

        didSave = true
        saveFeedbackTask = Task {
            do {
                try await Task.sleep(for: .seconds(2.4))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                didSave = false
            }
            saveFeedbackTask = nil
        }
    }
}

enum PercentageSliderScale {
    static let range = 0.0...100.0

    static func clampedValue(_ value: Double, minimumValue: Double) -> Double {
        min(max(value, minimumValue), range.upperBound)
    }

    static func parsedValue(_ text: String, minimumValue: Double) -> Double? {
        var number = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if number.last == "%" {
            number.removeLast()
            number = number.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let value = Double(number), value.isFinite else { return nil }
        return clampedValue(value.rounded(), minimumValue: minimumValue)
    }
}

private struct SettingsNavigationButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> Body {
        Body(configuration: configuration, isSelected: isSelected)
    }

    struct Body: View {
        let configuration: Configuration
        let isSelected: Bool

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .zDraftNavigationRow(selected: isSelected, hovered: isHovered || configuration.isPressed)
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(
                    reduceMotion ? nil : .easeOut(duration: 0.08),
                    value: configuration.isPressed
                )
        }
    }
}

enum SettingsTab: String, Identifiable {
    case general, translate, polish, providers, analytics, privacy, archiveHistory, shortcuts, about

    static let preferenceTabs: [SettingsTab] = [.general, .shortcuts]
    static let writingTabs: [SettingsTab] = [.polish, .translate, .providers]
    static let dataTabs: [SettingsTab] = [.analytics, .privacy]
    static let configurationTabs = preferenceTabs + writingTabs + dataTabs

    var id: String { rawValue }
    var label: String {
        switch self {
        case .general: "General"
        case .translate: "Translate"
        case .polish: "Polish"
        case .providers: "AI Providers"
        case .analytics: "Writing activity"
        case .privacy: "Privacy & data"
        case .archiveHistory: "Archive History"
        case .shortcuts: "Shortcuts"
        case .about: "About"
        }
    }
    var subtitle: String {
        switch self {
        case .general: "Choose how zDraft looks and how the main window behaves."
        case .translate: "Choose the target language and clipboard behavior."
        case .polish: "Make your message clearer while preserving its meaning."
        case .providers: "Choose which service handles Polish and Translate."
        case .analytics: "Activity on this Mac. Your AI provider bills you separately."
        case .privacy: "Review what your AI provider receives and manage data on this Mac."
        case .archiveHistory: "Review every nonempty Message archived from your Sessions."
        case .shortcuts: "Choose shortcuts and understand where they work."
        case .about: "Product information, updates, and support."
        }
    }
    var systemImage: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .translate: "translate"
        case .polish: "wand.and.stars"
        case .providers: "point.3.connected.trianglepath.dotted"
        case .analytics: "chart.xyaxis.line"
        case .privacy: "hand.raised"
        case .archiveHistory: "archivebox"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }

    var showsSaveStatus: Bool {
        [.general, .translate, .polish].contains(self)
    }
}

private enum UpdateCheckState {
    case idle
    case checking
    case upToDate(String)
    case available(String)
    case failed(String)

    var message: String {
        switch self {
        case .idle: "Check whether a newer zDraft version is available."
        case .checking: "Checking the latest published version…"
        case .upToDate(let version): "zDraft \(version) is up to date."
        case .available(let version): "zDraft \(version) is available."
        case .failed(let message): message
        }
    }

    var isChecking: Bool {
        if case .checking = self { return true }
        return false
    }

    var hasAvailableUpdate: Bool {
        if case .available = self { return true }
        return false
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

private struct EditablePercentageField: View {
    @Binding var value: Double
    let minimumValue: Double

    @State private var isEditing = false
    @State private var isHovered = false
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var integerValue: Int { Int(value.rounded()) }

    var body: some View {
        Group {
            if isEditing {
                HStack(spacing: 2) {
                    TextField("", text: $text)
                        .textFieldStyle(.plain)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .focused($isFocused)
                        .onSubmit(commitEdit)
                        .onExitCommand(perform: cancelEdit)
                    Text("%")
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                }
                .padding(.horizontal, 6)
                .frame(width: 52, height: 24)
                .background(ZDraftTheme.Palette.surfaceRaised)
                .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact))
                .overlay {
                    RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact)
                        .stroke(ZDraftTheme.Palette.accentBorder, lineWidth: ZDraftTheme.Stroke.regular)
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused && isEditing { commitEdit() }
                }
            } else {
                Button {
                    text = String(integerValue)
                    isEditing = true
                    isFocused = true
                } label: {
                    Text("\(integerValue)%")
                        .monospacedDigit()
                        .frame(width: 46, height: 24, alignment: .trailing)
                        .padding(.horizontal, 4)
                        .background {
                            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact)
                                .fill(isHovered ? ZDraftTheme.Palette.surfaceRaised : Color.clear)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.compact)
                                .stroke(isHovered ? ZDraftTheme.Palette.border : Color.clear, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .help("Click to enter a percentage")
                .accessibilityLabel("Percentage value")
                .accessibilityValue("\(integerValue) percent")
            }
        }
    }

    private func commitEdit() {
        if let parsed = PercentageSliderScale.parsedValue(text, minimumValue: minimumValue) {
            value = parsed
        }
        isEditing = false
    }

    private func cancelEdit() {
        isEditing = false
    }
}

private struct PolishVocabularyEntryRow: View {
    private enum Field {
        case term
        case aliases
    }

    let entry: PolishVocabularyEntry
    let onUpdate: (String, String) -> Void
    let onDelete: () -> Void

    @State private var termText: String
    @State private var aliasesText: String
    @FocusState private var focusedField: Field?

    init(
        entry: PolishVocabularyEntry,
        onUpdate: @escaping (String, String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.entry = entry
        self.onUpdate = onUpdate
        self.onDelete = onDelete
        _termText = State(initialValue: entry.term)
        _aliasesText = State(initialValue: entry.formattedAliases)
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Term", text: $termText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
                .focused($focusedField, equals: .term)

            TextField("Mishearings (optional)", text: $aliasesText)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .aliases)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Remove term from Polish vocabulary")
            .accessibilityLabel("Remove \(entry.term)")
        }
        .onChange(of: termText) { _, nextTerm in
            onUpdate(nextTerm, aliasesText)
        }
        .onChange(of: aliasesText) { _, nextAliases in
            onUpdate(termText, nextAliases)
        }
        .onChange(of: focusedField) { _, field in
            if field == nil {
                termText = entry.term
                aliasesText = entry.formattedAliases
            }
        }
        .onChange(of: entry) { _, updated in
            if focusedField == nil {
                if termText != updated.term { termText = updated.term }
                if aliasesText != updated.formattedAliases { aliasesText = updated.formattedAliases }
            }
        }
    }
}
