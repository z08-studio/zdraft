import Foundation
import XCTest
import ZDraftCore

@MainActor
final class CloudEngineTests: XCTestCase {
    func testDeepSeekRequestsJSONOnlyForSemanticCheck() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            let analysis = #"{"corrections":[],"questions":[]}"#
            return try .stream(parts: [recorder.requests.count == 1 ? analysis : "Done."])
        }
        defer { session.invalidateAndCancel() }
        let provider = try PersonalAIProvider(kind: .deepSeek, baseURL: AIProviderKind.deepSeek.baseURL,
                                              model: "deepseek-flash", apiKey: "synthetic-key")
        let engine = OpenRouterPolishEngine(session: session) { .init(personal: provider) }
        let result = try await engine.edit(.init(source: .init(draftID: UUID(), text: "done"), intent: .refine))
        XCTAssertEqual(result.text, "Done.")
        let first = try decodedBody(XCTUnwrap(recorder.requests.first))
        let final = try decodedBody(XCTUnwrap(recorder.requests.last))
        XCTAssertEqual(first["response_format"] as? [String: String], ["type": "json_object"])
        XCTAssertEqual(first["thinking"] as? [String: String], ["type": "disabled"])
        XCTAssertNil(final["response_format"])
        XCTAssertNil(final["thinking"])
    }

    func testUnambiguousPolishAlwaysChecksThenRewritesOnceWithRepairedInput() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            if recorder.requests.count == 1 {
                return try .stream(parts: [#"{"corrections":[{"original":"更新数剧了吗","replacement":"更新数据了吗？"}],"questions":[]}"#])
            }
            return try .stream(parts: ["数据更新了吗？"])
        }
        defer { session.invalidateAndCancel() }
        let engine = OpenRouterPolishEngine(session: session) {
            PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
        }
        let source = SourceSnapshot(draftID: UUID(), text: "更新数剧了吗")
        var history = PolishContext(styleExamples: ["Style sample"])
        history.earlierWording = ["Earlier wording"]
        let result = try await engine.edit(.init(source: source, intent: .refine, polishContext: history))
        XCTAssertEqual(result.text, "数据更新了吗？")
        XCTAssertNil(result.review)
        let payloads = try recorder.requests.map { request in
            let messages = try XCTUnwrap(try decodedBody(request)["messages"] as? [[String:String]])
            return try XCTUnwrap(messages.last?["content"])
        }
        XCTAssertEqual(payloads.count, 2)
        XCTAssertTrue(payloads.first?.contains("Earlier wording") == true)
        XCTAssertFalse(payloads.first?.contains("Style sample") == true)
        XCTAssertTrue(payloads.last?.contains("更新数据了吗？") == true)
        XCTAssertTrue(payloads.last?.contains("Style sample") == true)
        XCTAssertFalse(payloads.last?.contains("Earlier wording") == true)
    }

    func testInvalidAnalysisAndFailedRewriteNeverReturnAnIntermediateDraft() async throws {
        for invalid in [true, false] {
            let recorder = CloudRequestRecorder()
            let session = makeSession { request in
                recorder.record(request)
                if recorder.requests.count == 1 {
                    return try .stream(parts: [invalid ? "unexpected prose" : #"{"corrections":[],"questions":[]}"#])
                }
                return try .stream(parts: ["incomplete draft"], includeDone: false)
            }
            defer { session.invalidateAndCancel() }
            let engine = OpenRouterPolishEngine(session: session) {
                PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
            }
            let request = WritingEditRequest(source: .init(draftID: UUID(), text: "My draft"), intent: .refine)
            do {
                _ = try await engine.edit(request)
                XCTFail("A bad stage cannot enter the editor")
            } catch {
                XCTAssertEqual(recorder.requests.count, invalid ? 1 : 2)
                if invalid { XCTAssertTrue(error is PolishReview.Failure) }
                else { XCTAssertEqual(error as? PolishGenerationError, .incompleteOutput) }
            }
        }
    }

    func testFinalDraftCanMentionReviewKeysButCannotBeAnotherReview() async throws {
        let prose = #"Please document the "questions" and "corrections" fields."#
        let payload = #"{"corrections":[],"questions":[]}"#
        for answer in [prose, payload] {
            let session = makeSession { _ in try .stream(parts: [answer]) }
            defer { session.invalidateAndCancel() }
            let engine = OpenRouterPolishEngine(session: session) {
                PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
            }
            let source = SourceSnapshot(draftID: UUID(), text: prose)
            let request = WritingEditRequest(source: source, intent: .refine, reviewedTerms: ["fields"])
            do {
                let result = try await engine.edit(request)
                XCTAssertEqual(result.text, prose)
            } catch PolishReview.Failure.invalidReview {
                XCTAssertEqual(answer, payload)
            }
        }
    }

    func testPolishStreamPausesForReviewThenSendsTheCorrectedDraftAndDecisions() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            if recorder.requests.count == 1 {
                return try CloudMockResponse.stream(parts: [#"{"corrections":[],"questions":"#,
                    #"[{"original":"瑞森德","choices":["Resend"]}]}"#])
            }
            return try CloudMockResponse.stream(parts: ["用 Resend 发邮件。"])
        }
        defer { session.invalidateAndCancel() }
        let engine = OpenRouterPolishEngine(session: session) {
            PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
        }
        let draftID = UUID()
        let first = WritingEditRequest(source: SourceSnapshot(draftID: draftID, text: "用瑞森德发邮件"), intent: .refine)
        let response = try await engine.edit(first)
        let review = try XCTUnwrap(response.review)
        XCTAssertEqual(response.text, first.source.text)
        XCTAssertEqual(recorder.requests.count, 1)
        let decisions = [review.items[0].choices[0]]
        let source = SourceSnapshot(draftID: draftID, text: try review.applying(decisions))
        let final = try await engine.edit(WritingEditRequest(source: source, intent: .refine, reviewedTerms: decisions))
        XCTAssertEqual(final.text, "用 Resend 发邮件。")
        XCTAssertEqual(recorder.requests.count, 2)
        let body = try decodedBody(XCTUnwrap(recorder.requests.last))
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertFalse(try XCTUnwrap(messages.first?["content"]).contains("\"corrections\""))
        let data = Data(try XCTUnwrap(messages.last?["content"]).utf8)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["reviewedTerms"] as? [String], decisions)
        XCTAssertEqual(payload["sourceText"] as? String, "用Resend发邮件")
    }

    func testConnectionProbeUsesEachProvidersGenerationEndpointAndCurrentModel() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            if request.url?.host == "api.anthropic.com" { return CloudMockResponse.claudeText() }
            return try CloudMockResponse.stream(parts: ["OK"])
        }
        defer { session.invalidateAndCancel() }
        for kind in AIProviderKind.allCases {
            let base = kind == .custom ? "https://gateway.example.test/v1" : kind.baseURL
            let provider = try PersonalAIProvider(kind: kind, baseURL: base, model: "selected-model", apiKey: "fixture-key",
                                                  workspaceID: kind == .claude ? "wrkspc_test" : nil)
            try await provider.testConnection(session: session)
            let request = try XCTUnwrap(recorder.requests.last)
            let body = try decodedBody(request)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(body["model"] as? String, "selected-model")
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertEqual((body["messages"] as? [[String: String]])?.map { $0["content"] }, ["Reply with just the word OK."])
            if kind == .claude {
                XCTAssertEqual(request.url?.absoluteString, base + "/messages")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-key")
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-workspace-id"), "wrkspc_test")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            } else {
                XCTAssertEqual(request.url?.absoluteString, base + "/chat/completions")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
                XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
            }
        }
        XCTAssertEqual(recorder.requests.count, AIProviderKind.allCases.count)
        XCTAssertThrowsError(try PersonalAIProvider(kind: .claude, baseURL: "https://other.example/v1", model: "m", apiKey: "k"))
    }

    func testConnectionProbeDistinguishesFailedCredentialsModelNetworkAndTruncatedOutput() async throws {
        let provider = try PersonalAIProvider(kind: .gemini, baseURL: AIProviderKind.gemini.baseURL,
                                              model: "test-model", apiKey: "fixture-key")
        let cases: [(CloudMockResponse?, PolishGenerationError)] = [
            (.init(status: 401, chunks: []), .unauthorized),
            (.init(status: 404, chunks: []), .unavailable),
            (nil, .networkFailure),
            (try .stream(parts: ["partial"], includeDone: false), .incompleteOutput)
        ]
        var messages = Set<String>()
        for (response, expected) in cases {
            let recorder = CloudRequestRecorder()
            let session = makeSession { request in
                recorder.record(request)
                guard let response else { throw URLError(.notConnectedToInternet) }
                return response
            }
            defer { session.invalidateAndCancel() }
            do {
                try await provider.testConnection(session: session)
                XCTFail("An unusable model must not pass the connection test")
            } catch let error as PolishGenerationError {
                XCTAssertEqual(error, expected)
                messages.insert(error.connectionTestMessage)
            }
            XCTAssertEqual(recorder.requests.count, 1)
        }
        XCTAssertEqual(messages.count, cases.count)
    }

    func testClaudeWritingPreservesSystemInstructionsAndOnlyUsesCompleteVisibleText() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in recorder.record(request); return CloudMockResponse.claudeText() }
        defer { session.invalidateAndCancel() }
        let provider = try PersonalAIProvider(kind: .claude, baseURL: AIProviderKind.claude.baseURL, model: "claude-test", apiKey: "fixture")
        let engine = OpenRouterTranslationEngine(session: session) { .init(personal: provider) }
        let source = SourceSnapshot(draftID: UUID(), text: "好。")
        let request = TranslationRequest(source: source, targetLanguage: .english, candidateCount: 1)
        let result = try await engine.translate(request)
        XCTAssertEqual(result.candidates.map(\.text), ["OK"])
        let body = try decodedBody(XCTUnwrap(recorder.requests.first))
        XCTAssertFalse((body["system"] as? String ?? "").isEmpty)
        XCTAssertEqual((body["messages"] as? [[String: String]])?.map { $0["role"] }, ["user", "assistant", "user"])
        XCTAssertGreaterThan(body["max_tokens"] as? Int ?? 0, 0)
        for terminal in ["max_tokens", "tool_use", "refusal"] {
            var stream = PolishStreamAccumulator(format: .claudeMessages)
            try stream.append(line: #"data: {"type":"message_start"}"#)
            try stream.append(line: "")
            try stream.append(line: "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"\(terminal)\"}}")
            XCTAssertThrowsError(try stream.append(line: ""))
        }
    }

    func testCompletionSendsOnlyBoundedCursorTextAndPublishesOneWholeSuggestion() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            return try CloudMockResponse.stream(parts: [" next", " week"])
        }
        defer { session.invalidateAndCancel() }
        let engine = OpenRouterCompletionEngine(session: session) {
            PolishCloudConnection(model: .deepSeekPro, apiKey: "synthetic-key")
        }
        let request = WritingCompletionRequest(
            prefix: "PRIVATE_OLD_PREFIX" + String(repeating: "前", count: 2_000) + "I'll",
            suffix: " tomorrow" + String(repeating: "后", count: 1_000) + "PRIVATE_FAR_SUFFIX"
        )
        let outputs = try await collect(engine.complete(request))
        XCTAssertEqual(outputs, [" next week"])
        let captured = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(recorder.requests.count, 1)
        let body = try decodedBody(captured)
        assertRoute(body, request: captured, model: .deepSeekPro)
        XCTAssertEqual(body["max_tokens"] as? Int, 64)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        let payloadText = try XCTUnwrap(messages.last?["content"])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payloadText.utf8)) as? [String: String])
        XCTAssertEqual(Set(payload.keys), ["prefix", "suffix"])
        XCTAssertLessThanOrEqual(try XCTUnwrap(payload["prefix"]).utf8.count,
                                 OpenRouterCompletionEngine.maximumPrefixBytes)
        XCTAssertLessThanOrEqual(try XCTUnwrap(payload["suffix"]).utf8.count,
                                 OpenRouterCompletionEngine.maximumSuffixBytes)
        XCTAssertTrue(payload["prefix"]?.hasSuffix("I'll") == true)
        XCTAssertTrue(payload["suffix"]?.hasPrefix(" tomorrow") == true)
        XCTAssertFalse(payloadText.contains("PRIVATE_"))
        XCTAssertFalse(payloadText.contains("�"))
    }

    func testCompletionBudgetsMatchSupportedReasoningPolicies() async throws {
        for model in PolishCloudModel.allCases {
            let recorder = CloudRequestRecorder()
            let session = makeSession { request in
                recorder.record(request)
                return try CloudMockResponse.stream(parts: [" next week"])
            }
            let engine = OpenRouterCompletionEngine(session: session) {
                PolishCloudConnection(model: model, apiKey: "synthetic-key")
            }
            _ = try await collect(engine.complete(WritingCompletionRequest(prefix: "We can meet")))
            let captured = try XCTUnwrap(recorder.requests.first)
            let body = try decodedBody(captured)
            assertRoute(body, request: captured, model: model)
            let reasoning = try XCTUnwrap(body["reasoning"] as? [String: Any])
            if model == .geminiFlash {
                XCTAssertEqual(body["max_tokens"] as? Int, 2_048)
                XCTAssertEqual(reasoning["effort"] as? String, "low")
                XCTAssertNil(reasoning["enabled"])
                XCTAssertNil(reasoning["max_tokens"])
            } else {
                XCTAssertEqual(body["max_tokens"] as? Int, 64)
                XCTAssertEqual(reasoning["enabled"] as? Bool, false)
                XCTAssertNil(reasoning["effort"])
            }
            let budget = try PolishGenerationBudget.completion(messages: [], model: model)
            XCTAssertEqual(budget.timeout, 15)
            XCTAssertGreaterThan(try XCTUnwrap(budget.estimatedMaximumCost), 0)
            XCTAssertLessThanOrEqual(try XCTUnwrap(budget.estimatedMaximumCost), 0.25)
            session.invalidateAndCancel()
        }
    }

    func testCompletionAbstainsForEmptyAndTruncatedResults() async throws {
        for response in [
            try CloudMockResponse.stream(parts: []),
            try CloudMockResponse.stream(parts: [" unfinished"], finishReason: "length"),
            try CloudMockResponse.stream(parts: [" unfinished"], includeDone: false),
        ] {
            let session = makeSession { _ in response }
            let engine = OpenRouterCompletionEngine(session: session) {
                PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
            }
            let outputs = try await collect(engine.complete(WritingCompletionRequest(prefix: "We should")))
            XCTAssertEqual(outputs, [])
            session.invalidateAndCancel()
        }
    }

    func testCompletionCancellationDoesNotPublishPartialText() async throws {
        let recorder = CloudRequestRecorder()
        var response = try CloudMockResponse.stream(parts: [" partial"], includeDone: false)
        response.finishes = false
        let pendingResponse = response
        let session = makeSession { request in
            recorder.record(request)
            return pendingResponse
        }
        defer { session.invalidateAndCancel() }
        let engine = OpenRouterCompletionEngine(session: session) {
            PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
        }
        let task = Task { try await collect(engine.complete(WritingCompletionRequest(prefix: "We should"))) }
        for _ in 0..<100 where recorder.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(recorder.requests.count, 1)
        let start = ContinuousClock.now
        task.cancel()
        let outputs = try await task.value
        XCTAssertEqual(outputs, [])
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }

    func testMissingKeyAndDisabledCompletionNeverSendRequests() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            return try CloudMockResponse.stream(parts: ["should never send"])
        }
        defer { session.invalidateAndCancel() }
        let request = WritingCompletionRequest(prefix: "We should")
        let missing = OpenRouterCompletionEngine(session: session) {
            PolishCloudConnection(model: .geminiFlash, apiKey: " \n")
        }
        do {
            _ = try await collect(missing.complete(request))
            XCTFail("A missing key must fail before HTTP")
        } catch let error as PolishGenerationError {
            XCTAssertEqual(error, .missingAPIKey)
        }
        let disabled = OpenRouterCompletionEngine(session: session) {
            throw PolishGenerationError.completionDisabled
        }
        do {
            _ = try await collect(disabled.complete(request))
            XCTFail("Disabled completion must not resolve a request")
        } catch let error as PolishGenerationError {
            XCTAssertEqual(error, .completionDisabled)
        }
        XCTAssertTrue(recorder.requests.isEmpty)
    }

    func testPersonalProviderUsesConfiguredEndpointCredentialAndModelForPolishAndTranslation() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            if recorder.requests.count == 1 {
                return try CloudMockResponse.stream(parts: [#"{"corrections":[],"questions":[]}"#])
            }
            return try CloudMockResponse.stream(parts: ["See you tomorrow."])
        }
        defer { session.invalidateAndCancel() }
        let provider = try PersonalAIProvider(baseURL: "https://gateway.example.test/custom/v1/",
                                              model: "my-provider/writing", apiKey: "synthetic-personal")
        let connection: @Sendable () async throws -> PolishCloudConnection = { PolishCloudConnection(personal: provider) }
        let source = SourceSnapshot(draftID: UUID(), text: "See ya tomorrow.")
        _ = try await OpenRouterPolishEngine(session: session, connection: connection)
            .edit(WritingEditRequest(source: source, intent: .refine))
        _ = try await OpenRouterTranslationEngine(session: session, connection: connection)
            .translate(TranslationRequest(source: source))
        XCTAssertEqual(recorder.requests.count, 3)
        for request in recorder.requests {
            XCTAssertEqual(request.url?.absoluteString, "https://gateway.example.test/custom/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-personal")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-OpenRouter-Title"))
            let body = try decodedBody(request)
            XCTAssertEqual(Set(body.keys), ["messages", "model", "stream"])
            XCTAssertEqual(body["model"] as? String, provider.model)
            XCTAssertEqual(body["stream"] as? Bool, true)
        }
        for address in ["http://remote.example/v1", "https://user@remote.example/v1", "https://remote.example/v1?token=value"] {
            XCTAssertThrowsError(try PersonalAIProvider(baseURL: address, model: "example", apiKey: "unused"))
        }
    }

    func testTranslationUsesOneRequestPerVersionAndKeepsSourceSeparateFromPreviousOutput() async throws {
        let source = SourceSnapshot(draftID: UUID(), text: "这份先别发。\n\n说的是周报。")
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            return try CloudMockResponse.stream(parts: ["Hold the weekly report."])
        }
        defer { session.invalidateAndCancel() }
        let engine = OpenRouterTranslationEngine(session: session) {
            PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
        }
        var request = TranslationRequest(source: source)
        var tasks: [String] = []
        for attempt in 0...2 {
            if attempt > 0 {
                request.alternative = .init(previousTranslation: "Original model wording. An earlier conclusion.", attempt: attempt - 1)
            }
            let result = try await engine.translate(request)
            XCTAssertEqual(result.requestID, request.requestID)
            XCTAssertEqual(result.candidates.map(\.text), ["Hold the weekly report."])
            XCTAssertEqual(recorder.requests.count, attempt + 1)
            let call = try XCTUnwrap(recorder.requests.last)
            let body = try decodedBody(call)
            assertRoute(body, request: call, model: .geminiFlash)
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            XCTAssertEqual(messages.compactMap { $0["role"] }, ["system", "user", "assistant", "user"])
            let policy = try XCTUnwrap(messages[0]["content"])
            XCTAssertFalse(policy.contains("Original model wording"))
            let content = try XCTUnwrap(messages.last?["content"])
            XCTAssertFalse(content.contains("An earlier conclusion."))
            let parts = content.components(separatedBy: "\n\n")
            tasks.append(try XCTUnwrap(parts.first))
            let payload = try JSONDecoder().decode([String: String].self, from: Data(try XCTUnwrap(parts.last).utf8))
            XCTAssertEqual(payload["sourceText"], source.text)
            XCTAssertEqual(payload["previousOpening"], attempt > 0 ? "Original model wording." : nil)
            XCTAssertNil(payload["openingFocus"])
        }
        XCTAssertEqual(Set(tasks).count, 3)
    }

    func testProviderFailuresAreSanitizedAndNeverRetried() async throws {
        let recorder = CloudRequestRecorder()
        let session = makeSession { request in
            recorder.record(request)
            return CloudMockResponse(status: 401, chunks: [Data("PRIVATE_PROVIDER_DETAIL".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let engine = OpenRouterPolishEngine(session: session) {
            PolishCloudConnection(model: .geminiFlash, apiKey: "synthetic-key")
        }
        do {
            _ = try await engine.edit(WritingEditRequest(
                source: SourceSnapshot(draftID: UUID(), text: "整理这句话。"), intent: .refine
            ))
            XCTFail("Unauthorized generation must fail")
        } catch let error as PolishGenerationError {
            XCTAssertEqual(error, .unauthorized)
            XCTAssertFalse(error.localizedDescription.contains("PRIVATE_PROVIDER_DETAIL"))
            XCTAssertTrue(error.localizedDescription.contains("Settings → AI Providers"))
        }
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func testPolishConfigurationRetainsModelWhileDiscardingLegacyMode() throws {
        let data = Data(#"{"mode":"local","cloudModel":"deepseek/deepseek-v4-pro-0813"}"#.utf8)
        let configuration = try JSONDecoder().decode(PolishConfiguration.self, from: data)
        XCTAssertEqual(configuration.cloudModel, .deepSeekPro)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any]
        XCTAssertNil(encoded?["mode"])
        let unknown = try JSONDecoder().decode(PolishConfiguration.self,
                                              from: Data(#"{"cloudModel":"unknown"}"#.utf8))
        XCTAssertEqual(unknown.cloudModel, .geminiFlash)
    }

    private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> [String] {
        var values: [String] = []
        for try await value in stream { values.append(value) }
        return values
    }

    private func makeSession(
        handler: @escaping @Sendable (URLRequest) throws -> CloudMockResponse
    ) -> URLSession {
        CloudMockProtocol.state.set(handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudMockProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func decodedBody(_ request: URLRequest) throws -> [String: Any] {
        try Self.requestBody(request)
    }

    nonisolated private static func requestBody(_ request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                result.append(contentsOf: buffer.prefix(count))
            }
            data = result
        } else {
            throw CocoaError(.fileReadUnknown)
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func assertRoute(_ body: [String: Any], request: URLRequest, model: PolishCloudModel) {
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-key")
        XCTAssertEqual(body["model"] as? String, model.rawValue)
        XCTAssertEqual(body["stream"] as? Bool, true)
        let provider = body["provider"] as? [String: Any]
        XCTAssertEqual(provider?["only"] as? [String], [model.provider])
        XCTAssertEqual(provider?["allow_fallbacks"] as? Bool, false)
        XCTAssertEqual(provider?["require_parameters"] as? Bool, true)
        XCTAssertEqual(provider?["data_collection"] as? String, "deny")
        let prices = provider?["max_price"] as? [String: Double]
        XCTAssertEqual(prices?["prompt"], model.inputPriceCeiling)
        XCTAssertEqual(prices?["completion"], model.outputPriceCeiling)
        let reasoning = body["reasoning"] as? [String: Any]
        XCTAssertEqual(reasoning?["exclude"] as? Bool, true)
    }
}

private struct CloudMockResponse: Sendable {
    var status = 200
    var chunks: [Data]
    var finishes = true

    static func claudeText() -> Self {
        let events = [
            #"{"type":"message_start","message":{"role":"assistant"}}"#,
            #"{"type":"content_block_start","content_block":{"type":"thinking","thinking":""}}"#,
            #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"private reasoning"}}"#,
            #"{"type":"content_block_stop"}"#,
            #"{"type":"content_block_start","content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"OK"}}"#,
            #"{"type":"content_block_stop"}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
            #"{"type":"message_stop"}"#
        ]
        return Self(chunks: events.map { Data("data: \($0)\n\n".utf8) })
    }

    static func stream(parts: [String], finishReason: String = "stop", includeDone: Bool = true) throws -> Self {
        var chunks: [Data] = []
        for part in parts {
            let json = try JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "delta": ["content": part]]]])
            chunks.append(Data("data: ".utf8) + json + Data("\n\n".utf8))
        }
        if includeDone || finishReason != "stop" {
            let terminal = try JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "delta": [:], "finish_reason": finishReason]]])
            chunks.append(Data("data: ".utf8) + terminal + Data("\n\n".utf8))
        }
        if includeDone { chunks.append(Data("data: [DONE]\n\n".utf8)) }
        return Self(chunks: chunks)
    }
}

private final class CloudRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [URLRequest] = []

    var requests: [URLRequest] { lock.withLock { captured } }
    func record(_ request: URLRequest) { lock.withLock { captured.append(request) } }
}

private final class CloudProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (URLRequest) throws -> CloudMockResponse)?

    func set(_ handler: @escaping @Sendable (URLRequest) throws -> CloudMockResponse) {
        lock.withLock { self.handler = handler }
    }

    func respond(to request: URLRequest) throws -> CloudMockResponse {
        let handler = lock.withLock { self.handler }
        guard let handler else { throw CocoaError(.fileReadUnknown) }
        return try handler(request)
    }
}

private final class CloudMockProtocol: URLProtocol, @unchecked Sendable {
    static let state = CloudProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            // URLSession may replace httpBody with a one-shot stream before interception.
            // Materialize once so assertions and synthetic response selection see the same body.
            var captured = request
            if captured.httpBody == nil, let stream = captured.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var body = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
                captured.httpBody = body
            }
            let fixture = try Self.state.respond(to: captured)
            let response = HTTPURLResponse(url: request.url!, statusCode: fixture.status, httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in fixture.chunks { client?.urlProtocol(self, didLoad: chunk) }
            if fixture.finishes { client?.urlProtocolDidFinishLoading(self) }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
