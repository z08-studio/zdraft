import Foundation

public enum AIProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI, claude, gemini, deepSeek, custom

    public var id: Self { self }
    public var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .claude: "Claude"
        case .gemini: "Gemini"
        case .deepSeek: "DeepSeek"
        case .custom: "OpenAI-compatible"
        }
    }

    public var baseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .claude: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepSeek: "https://api.deepseek.com"
        case .custom: ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAI: "gpt-5.4-mini"
        case .claude: "claude-haiku-5-5"
        case .gemini: "gemini-3.1-flash-lite"
        case .deepSeek: "deepseek-flash"
        case .custom: ""
        }
    }

    fileprivate static func matching(_ address: String) -> Self {
        let normalized = address.hasSuffix("/") ? String(address.dropLast()) : address
        if normalized == "https://api.deepseek.com/v1" { return .deepSeek }
        return allCases.first { $0 != .custom && $0.baseURL == normalized } ?? .custom
    }
}

public struct PersonalAIProvider: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: AIProviderKind
    public let name: String
    public let baseURL: URL
    public let model: String
    public let apiKey: String
    public let workspaceID: String?

    public var displayName: String { name.isEmpty ? (kind == .custom ? baseURL.host ?? kind.title : kind.title) : name }

    public init(id: UUID = UUID(), kind: AIProviderKind? = nil, name: String = "",
                baseURL: String, model: String, apiKey: String, workspaceID: String? = nil) throws {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = kind ?? .matching(address)
        let workspace = workspaceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host)),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              kind == .custom || kind == .matching(address),
              workspace.isEmpty || (kind == .claude && workspace.utf8.count <= 256 &&
                  workspace.utf8.allSatisfy { (33...126).contains($0) }),
              !model.isEmpty, model.utf8.count <= 256, !model.contains(where: { $0.isNewline }),
              !key.isEmpty, key.utf8.count <= 8192, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw PolishGenerationError.invalidProvider
        }
        self.id = id
        self.kind = kind
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = url
        self.model = model
        self.apiKey = key
        self.workspaceID = workspace.isEmpty ? nil : workspace
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Previous versions saved just the endpoint, model and key in Keychain.
        try self.init(id: values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                      kind: values.decodeIfPresent(AIProviderKind.self, forKey: .kind),
                      name: values.decodeIfPresent(String.self, forKey: .name) ?? "",
                      baseURL: values.decode(String.self, forKey: .baseURL),
                      model: values.decode(String.self, forKey: .model),
                      apiKey: values.decode(String.self, forKey: .apiKey),
                      workspaceID: values.decodeIfPresent(String.self, forKey: .workspaceID))
    }
}
