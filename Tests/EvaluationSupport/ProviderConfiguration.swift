import Foundation

public struct ProviderConfiguration: Codable, Equatable, Sendable {
    public var name: String
    public var baseURL: String
    public var apiKey: String
    public var model: String

    public init(name: String, baseURL: String, apiKey: String, model: String) {
        self.name = name
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public var provider: AIProvider {
        AIProvider(rawValue: name) ?? .deepSeek
    }

    public static let deepSeekDefault = ProviderConfiguration(
        name: "DeepSeek",
        baseURL: "https://api.deepseek.com",
        apiKey: "",
        model: "deepseek-v4-flash"
    )
    public static let openAIDefault = ProviderConfiguration(
        name: "OpenAI",
        baseURL: "https://api.openai.com/v1",
        apiKey: "",
        model: "gpt-5-mini"
    )
    public static let openRouterDefault = ProviderConfiguration(
        name: "OpenRouter",
        baseURL: "https://openrouter.ai/api/v1",
        apiKey: "",
        model: "openai/gpt-5-mini"
    )
}

public enum AIProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case deepSeek = "DeepSeek"
    case openAI = "OpenAI"
    case openRouter = "OpenRouter"

    public var id: String { rawValue }

    public var defaultConfiguration: ProviderConfiguration {
        switch self {
        case .deepSeek: .deepSeekDefault
        case .openAI: .openAIDefault
        case .openRouter: .openRouterDefault
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .deepSeek: ["deepseek-v4-flash", "deepseek-chat", "deepseek-reasoner"]
        case .openAI: ["gpt-5-mini", "gpt-4.1-mini", "gpt-4o-mini"]
        case .openRouter: ["openai/gpt-5-mini", "openai/gpt-4.1-mini", "anthropic/claude-sonnet-4"]
        }
    }
}
