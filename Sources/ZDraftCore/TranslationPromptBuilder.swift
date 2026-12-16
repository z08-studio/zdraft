import Foundation

public enum TranslationPromptBuilder {
    public static let promptVersion = "whole-draft-translation-v2"

    private struct File: Decodable { let translate: Catalog }
    private struct Catalog: Decodable {
        let en: Instructions
        let examples: [String: [Example]]
    }
    private struct Instructions: Decodable {
        let shared: [String]
        let task: String
        let alternative: [String]
        let alternativeTask: String
        let approaches: [String]
    }
    private struct Example: Decodable {
        let scene: String
        let source: String
        let first: String?
        let previous: String?
        let alternative: String?
    }
    private struct Payload: Encodable {
        let sourceText: String
        var previousOpening: String?

        func message(task: String) throws -> ChatMessage {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = String(decoding: try encoder.encode(self), as: UTF8.self)
            return ChatMessage(role: "user", content: task + "\n\n" + data)
        }
    }
    private enum CatalogError: LocalizedError {
        case unavailable
        var errorDescription: String? { "The translation instructions could not be loaded. Reinstall this build of zdraft." }
    }

    private static let catalog: Result<Catalog, Error> = Result {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: "writing-prompts", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { throw CatalogError.unavailable }
        return file.translate
    }

    public static func messages(request: TranslationRequest) throws -> [ChatMessage] {
        let catalog = try catalog.get()
        let policy = catalog.en
        var instructions = policy.shared.map {
            $0.replacingOccurrences(of: "{{targetLanguage}}", with: request.targetLanguage.promptName)
        }
        var task = policy.task
        var input = Payload(sourceText: request.source.text)
        if let alternative = request.alternative {
            instructions += policy.alternative
            guard !policy.approaches.isEmpty else { throw CatalogError.unavailable }
            task += " " + policy.approaches[alternative.attempt % policy.approaches.count] + " " + policy.alternativeTask
            input.previousOpening = opening(of: alternative.previousTranslation)
        }
        var messages = [ChatMessage(role: "system", content: instructions.joined(separator: "\n\n"))]
        // A demonstration is a separate example conversation. The last turn is always the user's complete draft.
        if request.source.text.utf8.count <= 16_384,
           let example = example(for: request, in: catalog.examples[request.targetLanguage.rawValue] ?? []) {
            messages.append(try example.input.message(task: task))
            messages.append(ChatMessage(role: "assistant", content: example.output))
        }
        messages.append(try input.message(task: task))
        return messages
    }

    private static func example(for request: TranslationRequest, in examples: [Example]) -> (input: Payload, output: String)? {
        let source = request.source.text
        guard source.range(of: #"\p{Han}"#, options: .regularExpression) != nil else { return nil }
        let scene: String
        if hasFixedStructure(source) { scene = "markup" }
        else if source.contains("PR") || source.contains("代码") || source.contains("测试") { scene = "technical" }
        else if source.contains("我爸") || source.contains("我妈") || source.contains("那天") { scene = "story" }
        else if source.contains("评审") && source.contains("他说") { scene = "reference" }
        else if source.contains("周报") || source.hasPrefix("这份") { scene = "report" }
        else if source.contains("之前") || source.contains("截止") { scene = "deadline" }
        else if source.contains("方便") || source.contains("能不能") || source.contains("发我") { scene = "request" }
        else if source.contains("觉得") || source.contains("感觉") || source.contains("体验") { scene = "feedback" }
        else if source.components(separatedBy: "\n\n").count >= 3 { scene = "analysis" }
        else if source.count < 10 { scene = "short" }
        else { return nil }

        for item in examples where item.scene == scene {
            if request.alternative != nil {
                if let old = item.previous ?? item.first, let new = item.alternative {
                    return (Payload(sourceText: item.source, previousOpening: opening(of: old)), new)
                }
            } else if let translation = item.first {
                return (Payload(sourceText: item.source), translation)
            }
        }
        return nil
    }

    private static func opening(of text: String) -> String {
        let prefix = String(text.prefix(280))
        var opening = prefix
        prefix.enumerateSubstrings(in: prefix.startIndex..<prefix.endIndex, options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            opening = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            stop = true
        }
        return opening
    }

    private static func hasFixedStructure(_ source: String) -> Bool {
        source.range(of: #"(?m)^[\t ]*(?:#{1,6}\s|[-*+]\s|\d+[.)]\s|[>|]|```|~~~)"#, options: .regularExpression) != nil
    }
}
