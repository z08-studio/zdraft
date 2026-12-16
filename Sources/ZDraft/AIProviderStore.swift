import Combine
import Foundation
import ZDraftCore

struct AIProviderProfiles: Codable, Equatable {
    var providers: [PersonalAIProvider] = []
    var activeID: UUID?
    var importedFiles: Set<String>?

    var active: PersonalAIProvider? { providers.first { $0.id == activeID } }
}

struct PreviousProviders: Identifiable {
    let id: String
    let profiles: AIProviderProfiles

    var summary: String {
        profiles.providers.map { "\($0.displayName) · \($0.model)" }.joined(separator: ", ")
    }
}

struct AIProviderStore {
    let directory: URL
    private var file: URL { directory.appending(path: "local.json") }

    func load() throws -> AIProviderProfiles {
        do {
            return try read(file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return AIProviderProfiles()
        }
    }

    // Earlier releases hashed a service and account ID into the filename. Without a
    // session, only the user can decide which of those connections to use.
    func previous(excluding imported: Set<String>) -> [PreviousProviders] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ) else { return [] }

        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            let name = url.lastPathComponent
            guard name.wholeMatch(of: /[a-f0-9]{64}\.json/) != nil, !imported.contains(name),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let profiles = try? read(url), !profiles.providers.isEmpty else { return nil }
            return PreviousProviders(id: name, profiles: profiles)
        }
    }

    private func read(_ url: URL) throws -> AIProviderProfiles {
        let profiles = try JSONDecoder().decode(AIProviderProfiles.self, from: Data(contentsOf: url))
        guard Set(profiles.providers.map(\.id)).count == profiles.providers.count else {
            throw PolishGenerationError.invalidProvider
        }
        return profiles
    }

    func save(_ profiles: AIProviderProfiles) throws {
        try ConfigStore.writePrivateConfiguration(JSONEncoder().encode(profiles), to: file)
    }
}

@MainActor
final class ProviderSettingsStore: ObservableObject {
    @Published private(set) var providerProfiles = AIProviderProfiles()
    @Published private(set) var previous: [PreviousProviders] = []
    @Published private(set) var providerStorageError: String?
    @Published private(set) var accessRevision = UUID()
    private let storage: AIProviderStore

    init(storage: AIProviderStore) {
        self.storage = storage
        loadPersonalProvider()
    }

    convenience init(environment: ApplicationEnvironment = .current) {
        self.init(storage: AIProviderStore(directory: environment.applicationSupportDirectoryURL.appending(path: "AI Providers")))
    }

    var personalProvider: PersonalAIProvider? { providerProfiles.active }
    var accessMessage: String? {
        if let providerStorageError { return providerStorageError }
        if personalProvider != nil { return nil }
        if !previous.isEmpty { return "Import your previous connections in Settings → AI Providers." }
        return "Choose a provider in Settings → AI Providers to use Polish and Translate."
    }

    func loadPersonalProvider() {
        do {
            let saved = try storage.load()
            providerStorageError = nil
            apply(saved)
        } catch {
            providerStorageError = "Could not read your saved AI providers. Check the file and try again."
            providerProfiles = AIProviderProfiles()
            previous = []
            accessRevision = UUID()
        }
    }

    private func apply(_ saved: AIProviderProfiles) {
        let changed = saved.active != personalProvider
        providerProfiles = saved
        previous = storage.previous(excluding: saved.importedFiles ?? [])
        if changed { accessRevision = UUID() }
    }

    private func update(_ change: (inout AIProviderProfiles) throws -> Void) throws {
        var profiles = try storage.load()
        try change(&profiles)
        try storage.save(profiles)
        apply(profiles)
    }

    func importProfiles(_ item: PreviousProviders) throws {
        try update { profiles in
            guard storage.previous(excluding: profiles.importedFiles ?? []).contains(where: {
                $0.id == item.id && $0.profiles == item.profiles
            }) else { throw PolishGenerationError.invalidProvider }
            let existing = Set(profiles.providers.map(\.id))
            guard item.profiles.providers.allSatisfy({ !existing.contains($0.id) }) else {
                throw PolishGenerationError.invalidProvider
            }
            if profiles.providers.isEmpty { profiles.activeID = item.profiles.active?.id }
            profiles.providers.append(contentsOf: item.profiles.providers)
            profiles.importedFiles = (profiles.importedFiles ?? []).union([item.id])
        }
    }

    func saveProvider(_ provider: PersonalAIProvider) throws {
        try update { profiles in
            if let index = profiles.providers.firstIndex(where: { $0.id == provider.id }) {
                profiles.providers[index] = provider
            } else {
                if profiles.providers.isEmpty { profiles.activeID = provider.id }
                profiles.providers.append(provider)
            }
        }
    }

    func selectProvider(_ id: UUID) throws {
        try update { profiles in
            guard profiles.providers.contains(where: { $0.id == id }) else { throw PolishGenerationError.invalidProvider }
            profiles.activeID = id
        }
    }

    func removeProvider(_ id: UUID) throws {
        try update { profiles in
            profiles.providers.removeAll { $0.id == id }
            if profiles.activeID == id { profiles.activeID = nil }
        }
    }

    func writingConnection() throws -> PolishCloudConnection {
        guard let personalProvider else { throw PolishGenerationError.missingAPIKey }
        return PolishCloudConnection(personal: personalProvider)
    }
}
