import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct PolishCloudConnection: Sendable {
    public var model: PolishCloudModel
    public var personal: PersonalAIProvider?
    public var apiKey: String

    public init(personal: PersonalAIProvider) {
        self.init(model: .geminiFlash, apiKey: personal.apiKey)
        self.personal = personal
    }

    func writingBudget(messages: [ChatMessage], source: String) throws -> PolishGenerationBudget {
        if personal != nil {
            guard source.utf8.count <= 512_000 else { throw PolishGenerationError.inputTooLong }
            return .init(maximumTokens: 0, maximumResponseBytes: 1_048_576, timeout: 120, estimatedMaximumCost: nil)
        }
        return try .cloud(messages: messages, source: source, model: model)
    }

    public init(model: PolishCloudModel, apiKey: String) {
        self.model = model
        self.apiKey = apiKey
    }
}

/// One transport policy for all cloud operations. Business-specific adapters choose prompts
/// and output budgets without weakening routing, privacy, cancellation, or stream validation.
struct OpenRouterClient: Sendable {
    private let stream: PolishStreamClient

    init(session: URLSession? = nil) {
        if let session {
            stream = PolishStreamClient(session: session)
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.urlCredentialStorage = nil
            configuration.httpCookieStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            stream = PolishStreamClient(session: URLSession(
                configuration: configuration, delegate: OpenRouterNoRedirectDelegate(), delegateQueue: nil
            ))
        }
    }

    func generate(
        connection: PolishCloudConnection,
        messages: [ChatMessage],
        budget: PolishGenerationBudget,
        outputPolicy: ModelStreamOutputPolicy = .rewrite,
        semanticCheck: Bool = false,
        onProgress: @escaping @Sendable (String) async -> Void = { _ in }
    ) async throws -> String {
        try Task.checkCancellation()
        let key = connection.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw PolishGenerationError.missingAPIKey }
        if let provider = connection.personal, provider.kind == .claude {
            var request = URLRequest(url: provider.baseURL.appending(path: "messages"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue(provider.workspaceID, forHTTPHeaderField: "anthropic-workspace-id")
            let turns = messages.filter { $0.role != "system" }
            let sourceBytes = turns.reduce(0) { $0 + $1.content.utf8.count }
            var body: [String: Any] = [
                "model": provider.model, "stream": true,
                "max_tokens": max(1024, min(128_000, sourceBytes + 1024)),
                "messages": turns.map { ["role": $0.role, "content": $0.content] }
            ]
            let system = messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n\n")
            if !system.isEmpty { body["system"] = system }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await stream.generate(urlRequest: request, budget: budget, outputPolicy: outputPolicy,
                                             format: .claudeMessages, onProgress: onProgress)
        }
        let endpoint = connection.personal?.baseURL.appending(path: "chat/completions")
            ?? URL(string: "https://openrouter.ai/api/v1/chat/completions")!
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encodedMessages = try JSONSerialization.jsonObject(with: JSONEncoder().encode(messages))
        if let personal = connection.personal {
            var body: [String: Any] = [
                "model": personal.model, "messages": encodedMessages, "stream": true
            ]
            if semanticCheck, personal.kind == .deepSeek,
               ["deepseek-flash", "deepseek-v4-pro"].contains(personal.model) {
                // A short JSON check precedes the full rewrite. Leave the rewrite and other providers untouched.
                body["thinking"] = ["type": "disabled"]
                body["response_format"] = ["type": "json_object"]
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await stream.generate(urlRequest: request, budget: budget, outputPolicy: outputPolicy, onProgress: onProgress)
        }
        request.setValue(ApplicationEnvironment.productName, forHTTPHeaderField: "X-OpenRouter-Title")
        let model = connection.model
        // Gemini 3.8 Flash supports low/medium/high only and cannot turn thinking off.
        // Completion budgets include its mandatory reasoning; exclude hides, not disables it.
        // https://ai.google.dev/gemini-api/docs/thinking#controlling_thinking
        let reasoning: [String: Any] = model == .geminiFlash
            ? ["effort": "low", "exclude": true] : ["enabled": false, "exclude": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model.rawValue, "messages": encodedMessages,
            "temperature": 0, "stream": true, "max_tokens": budget.maximumTokens,
            "reasoning": reasoning,
            "provider": [
                "only": [model.provider], "order": [model.provider],
                "ignore": model.ignoredProviders, "allow_fallbacks": false,
                "require_parameters": true, "data_collection": "deny",
                "max_price": ["prompt": model.inputPriceCeiling,
                              "completion": model.outputPriceCeiling, "request": 0]
            ]
        ])
        // A failed or canceled generation is never retried behind the user's back.
        let text = try await stream.generate(urlRequest: request, budget: budget,
                                             outputPolicy: outputPolicy, onProgress: onProgress)
        try Task.checkCancellation()
        return text
    }
}

extension PersonalAIProvider {
    public func testConnection(session: URLSession? = nil) async throws {
        let probe = ChatMessage(role: "user", content: "Reply with just the word OK.")
        let budget = PolishGenerationBudget(maximumTokens: 0, maximumResponseBytes: 65_536,
                                            timeout: 30, estimatedMaximumCost: nil)
        _ = try await OpenRouterClient(session: session).generate(connection: .init(personal: self),
                                                                  messages: [probe], budget: budget)
    }
}

private final class OpenRouterNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Neither message text nor authorization may follow an unexpected redirect.
        completionHandler(nil)
    }
}
