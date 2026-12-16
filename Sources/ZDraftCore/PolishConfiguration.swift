import Foundation

public enum PolishCloudModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case geminiFlash = "google/gemini-3.8-flash"
    case deepSeekPro = "deepseek/deepseek-v4-pro-0813"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .geminiFlash: "Gemini 3.8 Flash"
        case .deepSeekPro: "DeepSeek V4 Pro"
        }
    }
    public var provider: String {
        self == .geminiFlash ? "google-ai-studio" : "deepinfra/fp8"
    }
    public var ignoredProviders: [String] {
        self == .geminiFlash ? ["google-ai-studio/flex", "google-ai-studio/priority"] : []
    }
    /// Route-price ceilings, not a claim about current pricing. The server enforces these too.
    public var inputPriceCeiling: Double { self == .geminiFlash ? 0.75 : 1.32 }
    public var outputPriceCeiling: Double { self == .geminiFlash ? 3.75 : 3.96 }
    public var maximumOutputTokens: Int { self == .geminiFlash ? 65_536 : 384_000 }
}

public struct PolishConfiguration: Codable, Equatable, Sendable {
    public var cloudModel: PolishCloudModel

    public init(cloudModel: PolishCloudModel = .geminiFlash) {
        self.cloudModel = cloudModel
    }

    private enum CodingKeys: String, CodingKey { case cloudModel }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cloudModel = (try? container.decode(PolishCloudModel.self, forKey: .cloudModel)) ?? .geminiFlash
    }

    /// Preferences and vocabulary are sent as prompt text; credentials must never be placed in those fields.
    public static func validatePreferences(
        _ text: String,
        vocabulary: [PolishVocabularyEntry] = []
    ) throws {
        if text.contains("sk-or-v1-") || PolishVocabularyEntry.containsCredential(vocabulary) {
            throw PolishGenerationError.credentialInPreferences
        }
    }
}

public enum PolishGenerationError: LocalizedError, Equatable {
    case completionDisabled
    case invalidProvider
    case missingAPIKey
    case credentialInPreferences
    case inputTooLong
    case costLimitExceeded
    case timedOut
    case incompleteOutput
    case invalidStream
    case unauthorized
    case insufficientCredit
    case rateLimited
    case unavailable
    case networkFailure

    public var errorDescription: String? {
        switch self {
        case .completionDisabled: "Enable cloud completion in Settings → Completion to receive suggestions."
        case .invalidProvider: "Check the endpoint, model ID, and API key in Settings → AI Providers. Use HTTPS or a local loopback address."
        case .missingAPIKey: "Add your API key in Settings → AI Providers."
        case .credentialInPreferences: "Move the API key from Polish preferences to Settings → AI Providers before continuing."
        case .inputTooLong: "This message exceeds the model's available context. Use a shorter message; nothing was sent."
        case .costLimitExceeded: "This message exceeds the $0.25 per-request cost estimate limit. Use a shorter message; nothing was sent."
        case .timedOut: "The model request timed out. Your original text is unchanged. You can retry when ready."
        case .incompleteOutput: "The result was cut off before it finished. Your original text is unchanged; no partial result can be accepted."
        case .invalidStream: "The model returned an invalid response. Your original text is unchanged."
        case .unauthorized: "Check the API key and its model permissions in Settings → AI Providers."
        case .insufficientCredit: "Your provider account has insufficient credit. Your original text is unchanged."
        case .rateLimited: "Your provider is busy or rate-limited. Wait a moment before trying again."
        case .unavailable: "Your provider could not serve this model. Check the model ID and API base URL in Settings → AI Providers."
        case .networkFailure: "Could not connect to the model. Check the connection and try again. Your original text is unchanged."
        }
    }

    public var connectionTestMessage: String {
        switch self {
        case .unauthorized: "Access denied. Check the API key and its permissions."
        case .insufficientCredit: "The provider reports insufficient credit."
        case .rateLimited: "Rate limit reached. Try again later."
        case .timedOut, .networkFailure: "Could not reach the provider. Check the network and endpoint."
        case .invalidStream, .incompleteOutput: "The model did not return a complete text response."
        default: "Request failed. Check the model ID and API endpoint."
        }
    }
}

public struct PolishGenerationBudget: Equatable, Sendable {
    public var maximumTokens: Int
    public var maximumResponseBytes: Int
    public var timeout: TimeInterval
    public var estimatedMaximumCost: Double?

    public static func cloud(messages: [ChatMessage], source: String, model: PolishCloudModel) throws -> Self {
        let outputBound = max(2048, Int(Double(source.utf8.count) * 0.75) + 2048)
        return try cloud(messages: messages, maximumTokens: outputBound, model: model,
                         maximumResponseBytes: 1_048_576, timeout: 120)
    }

    public static func completion(messages: [ChatMessage], model: PolishCloudModel) throws -> Self {
        // Gemini 3.8 Flash requires at least low thinking; OpenRouter counts reasoning in
        // output tokens and cannot enforce a separate thinking budget for Gemini 3. Leave
        // headroom for that work instead of giving a 64-token phrase budget to the whole call.
        // DeepSeek supports disabling reasoning, so it keeps the short output allowance.
        // https://openrouter.ai/docs/guides/best-practices/reasoning-tokens
        let maximumTokens = model == .geminiFlash ? 2_048 : 64
        return try cloud(messages: messages, maximumTokens: maximumTokens, model: model,
                         maximumResponseBytes: 16_384, timeout: 15)
    }

    private static func cloud(
        messages: [ChatMessage],
        maximumTokens: Int,
        model: PolishCloudModel,
        maximumResponseBytes: Int,
        timeout: TimeInterval
    ) throws -> Self {
        let inputBound = try JSONEncoder().encode(messages).count + 1024
        guard maximumTokens <= model.maximumOutputTokens, inputBound + maximumTokens < 1_000_000 else {
            throw PolishGenerationError.inputTooLong
        }
        // This estimate guards each request, including each candidate in a translation.
        let cost = 1.10 * (Double(inputBound) * model.inputPriceCeiling
            + Double(maximumTokens) * model.outputPriceCeiling) / 1_000_000
        guard cost <= 0.25 else { throw PolishGenerationError.costLimitExceeded }
        return Self(maximumTokens: maximumTokens, maximumResponseBytes: maximumResponseBytes,
                    timeout: timeout, estimatedMaximumCost: cost)
    }
}
