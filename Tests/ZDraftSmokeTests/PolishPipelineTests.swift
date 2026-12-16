import Foundation
import ZDraftCore

func polishStreamData(content: String, finishReason: String = "stop") throws -> Data {
    let chunk = try JSONSerialization.data(withJSONObject: ["choices": [
        ["index": 0, "delta": ["content": content], "finish_reason": finishReason]
    ]])
    return Data(("data: " + String(decoding: chunk, as: UTF8.self) + "\n\ndata: [DONE]\n\n").utf8)
}

func testPolishStreamingAndCloudBoundaries() async throws {
    var stream = PolishStreamAccumulator()
    for line in [": keepalive", "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning\":\"hidden\"}}]}", "",
                 "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"整理完成。\"}}]}", "",
                 "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}", "",
                 "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}],\"usage\":{\"cost\":0.001}}", "",
                 "data: [DONE]", ""] {
        try stream.append(line: line)
    }
    let finalText = try stream.finish()
    precondition(finalText == "整理完成。")
    for malformed in [
        "data: {\"choices\":[{\"delta\":{\"content\":\"Partial\"}}]}\n\n",
        "data: {\"choices\":[{\"delta\":{\"content\":\"Partial\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n",
        "data: {\"error\":{\"message\":\"private provider diagnostic\"}}\n\n",
        "data: {broken json}\n\n",
        "data: [DONE]\n\n"
    ] {
        do {
            var invalid = PolishStreamAccumulator()
            for line in malformed.components(separatedBy: "\n") { try invalid.append(line: line) }
            _ = try invalid.finish()
            preconditionFailure("Expected an incomplete or malformed stream to fail")
        } catch is PolishGenerationError {}
    }

    let legacy = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
    let future = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"polish":{"mode":"openRouter","cloudModel":"unknown-future-model"}}"#.utf8))
    precondition(future == legacy)
    var cloud = AppConfiguration()
    cloud.writingPreferences = "Use clear paragraphs."
    let decoded = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(cloud))
    precondition(decoded == cloud)

    let source = SourceSnapshot(draftID: UUID(), text: "请把这个想法整理清楚，这个想法需要整理清楚。")
    let writing = WritingEditRequest(source: source, intent: .refine, writingPreferences: "Keep a friendly tone.",
        personalTerms: [PersonalTermHint(observedForm: "PRIVATE_NAME", canonicalForm: "PRIVATE_CANONICAL", evidenceCount: 4)],
        historyExamples: [PolishHistoryExample(sourceText: "PRIVATE_HISTORY", finalText: "PRIVATE_FINAL")])
    for model in PolishCloudModel.allCases {
        let engine = OpenRouterPolishEngine(session: makeMockSession()) {
            PolishCloudConnection(model: model, apiKey: "synthetic-key")
        }
        MockURLProtocol.handler = { request in
            precondition(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-key")
            let data = try requestBodyData(request)
            let encoded = String(decoding: data, as: UTF8.self)
            precondition(!encoded.contains("PRIVATE_"))
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(body["model"] as? String == model.rawValue)
            precondition(body["stream"] as? Bool == true)
            let provider = body["provider"] as! [String: Any]
            precondition(provider["only"] as? [String] == [model.provider])
            precondition(provider["allow_fallbacks"] as? Bool == false)
            precondition(provider["data_collection"] as? String == "deny")
            precondition(provider["require_parameters"] as? Bool == true)
            let reasoning = body["reasoning"] as! [String: Any]
            precondition(reasoning["exclude"] as? Bool == true)
            if model == .deepSeekPro { precondition(reasoning["enabled"] as? Bool == false) }
            else { precondition(reasoning["effort"] as? String == "low") }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream; charset=utf-8"])!
            let output = encoded.contains("semantic check") ? #"{"corrections":[],"questions":[]}"# : "请把这个想法整理清楚。"
            return (response, try polishStreamData(content: output))
        }
        let result = try await engine.edit(writing)
        precondition(result.text == "请把这个想法整理清楚。")
    }

    let longSource = String(repeating: "这是用于预算测试的合成文本。", count: 800)
    let messages = PromptBuilder.inputPolishMessages(request: makeTestPolishRequest(input: longSource))
    let budget = try PolishGenerationBudget.cloud(messages: messages, source: longSource, model: .geminiFlash)
    precondition(budget.maximumTokens > 4096 && budget.estimatedMaximumCost! < 0.25)
    let expensiveSource = String(repeating: "x", count: 70_000)
    do {
        _ = try PolishGenerationBudget.cloud(
            messages: [ChatMessage(role: "user", content: expensiveSource)],
            source: expensiveSource, model: .geminiFlash
        )
        preconditionFailure("Cloud cost overflow must fail before sending")
    } catch let error as PolishGenerationError { precondition(error == .costLimitExceeded) }
}

func testPolishContentInvariantsAllowReorganization() throws {
    let table = "| 项目 | 耗时 |\n| --- | --- |\n| A | 3 ms |\n| B | 5 ms |"
    let original = "以下是两次观测。\n\n" + table + "\n\n这些不是平均值。"
    let request = makeTestPolishRequest(input: original)
    _ = try PolishResultValidator.validate(PolishResult(requestID: request.requestID,
        polishedText: "以下是两次观测，并非平均值。\n\n" + table), for: request)
    let prose = "以下是两次观测，并非平均值：A 耗时 3 ms，B 耗时 5 ms。"
    _ = try PolishResultValidator.validate(PolishResult(requestID: request.requestID,
        polishedText: prose), for: request)
    precondition(PolishResultValidator.reviewWarning(original: original, polished: prose) == nil)

    let repeats = makeTestPolishRequest(input: String(repeating: "运行 `swift test`，然后提交。", count: 20))
    let result = PolishResult(requestID: repeats.requestID, polishedText: "运行 `swift test`，然后提交。")
    _ = try PolishResultValidator.validate(result, for: repeats)
    precondition(PolishResultValidator.reviewWarning(original: repeats.source.text, polished: result.polishedText) != nil)

    let fence = "````markdown\n```swift\nlet value = 1\n```\n````"
    let codeRequest = makeTestPolishRequest(input: "保留代码：\n" + fence)
    precondition(codeRequest.source.protectedSpans.filter { $0.kind == .codeBlock }.map(\.anchor.exactText) == [fence])
    _ = try PolishResultValidator.validate(PolishResult(requestID: codeRequest.requestID,
        polishedText: fence + "\n保留以上代码。"), for: codeRequest)
    let changedCode = fence.replacingOccurrences(of: "value = 1", with: "value = 2")
    _ = try PolishResultValidator.validate(PolishResult(requestID: codeRequest.requestID,
        polishedText: changedCode), for: codeRequest)
    precondition(PolishResultValidator.reviewWarning(original: codeRequest.source.text, polished: changedCode) != nil)

    // A numbered list of parallel features is not an immutable sequence of execution steps.
    let features = makeTestPolishRequest(input: """
        我们计划将该 extention 的名字改为 ztab，该 app 的突出功能：
        1. 提供跨 windows 的 tab 管理能力
        2. 提供跨 windows 的 pin tab 能力
        3. 优秀的快捷键以及交互设计
        请帮我完成这个转变需要做的调整。
        """)
    let organized = "我们计划将扩展改名为 ztab。它支持跨窗口管理和固定标签页，并提供优秀的快捷键与交互设计。请帮我完成这次转变所需的调整。"
    _ = try PolishResultValidator.validate(PolishResult(requestID: features.requestID,
        polishedText: organized), for: features)
    precondition(PolishResultValidator.reviewWarning(original: features.source.text, polished: organized) == nil)

    let corrections = makeTestPolishRequest(input: "使用 https://old.example ，不对，改用 https://new.example 。运行 `swift build`，更正，是运行 `swift test`。")
    let corrected = "使用 https://new.example ，并运行 `swift test`。"
    let correctedResult = try PolishResultValidator.validate(PolishResult(requestID: corrections.requestID,
        polishedText: corrected), for: corrections)
    precondition(correctedResult.polishedText == corrected)
    // A simple literal-change cue cannot infer that the old values were explicitly retracted.
    // It remains advisory so this legitimate correction can still be copied or adopted.
    precondition(PolishResultValidator.reviewWarning(original: corrections.source.text, polished: corrected) != nil)

    let punctuation = makeTestPolishRequest(input: "这个版本先别发不是取消发布是等测试通过再发另外文档可以先更新")
    let punctuated = "这个版本暂缓发布，等测试通过后再发，并不是取消发布。文档可以先更新。"
    _ = try PolishResultValidator.validate(PolishResult(requestID: punctuation.requestID,
        polishedText: punctuated), for: punctuation)
    precondition(PolishResultValidator.reviewWarning(original: punctuation.source.text, polished: punctuated) == nil)
    precondition(PolishResultValidator.reviewWarning(original: "> 文档可以先更新,版本先别发", polished: "> 文档可以先更新，版本暂缓发布。") == nil)
    precondition(PolishResultValidator.reviewWarning(original: "运行 `swift test`。", polished: "运行 swift test。") == nil)
    precondition(PolishResultValidator.reviewWarning(original: "```swift\nlet value = 1\n```", polished: "~~~swift\nlet value = 1\n~~~") == nil)

    for invalid in [
        PolishResult(requestID: UUID(), polishedText: "Unrelated result"),
        PolishResult(requestID: punctuation.requestID, polishedText: " \n\t ")
    ] {
        do {
            _ = try PolishResultValidator.validate(invalid, for: punctuation)
            preconditionFailure("Empty or stale results must remain unavailable")
        } catch let error as PolishResultValidationError {
            precondition(error == (invalid.requestID == punctuation.requestID ? .emptyPolishedText : .requestMismatch))
        }
    }
}
