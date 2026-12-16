import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ModelStreamOutputPolicy: Equatable, Sendable {
    case rewrite
    case completion
}

public enum ModelStreamFormat: Sendable {
    case chatCompletions, claudeMessages
}

/// SSE framing and completion validation are shared by all cloud writing operations.
/// A preview is never a successful result until both the finish reason and DONE are verified.
public struct PolishStreamAccumulator: Sendable {
    public private(set) var text = ""
    public private(set) var sawDone = false
    public private(set) var finishReason: String?
    private var eventLines: [String] = []
    private var eventByteCount = 0
    private var textByteCount = 0
    private let maximumBytes: Int
    private let outputPolicy: ModelStreamOutputPolicy
    private let format: ModelStreamFormat
    private var claudeMessageStarted = false

    public init(maximumBytes: Int = 1_048_576, outputPolicy: ModelStreamOutputPolicy = .rewrite,
                format: ModelStreamFormat = .chatCompletions) {
        self.maximumBytes = maximumBytes
        self.outputPolicy = outputPolicy
        self.format = format
    }

    public mutating func append(line: String) throws {
        if line.isEmpty { try flushEvent(); return }
        guard line.hasPrefix("data:") else { return }
        var value = String(line.dropFirst(5))
        if value.hasPrefix(" ") { value.removeFirst() }
        // Include framing so a stream of empty data lines cannot grow eventLines unbounded.
        eventByteCount += value.utf8.count + 1
        guard eventByteCount <= maximumBytes else { throw PolishGenerationError.invalidStream }
        eventLines.append(value)
    }

    public mutating func finish() throws -> String {
        try flushEvent()
        guard sawDone, finishReason == "stop" else { throw PolishGenerationError.incompleteOutput }
        // Completion whitespace joins the surrounding text; an empty, completed response is
        // an intentional abstention. Rewrites still require a nonempty, trimmed result.
        if outputPolicy == .completion { return text }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PolishGenerationError.invalidStream
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func flushEvent() throws {
        guard !eventLines.isEmpty else { return }
        let payload = eventLines.joined(separator: "\n")
        eventLines.removeAll(keepingCapacity: true)
        eventByteCount = 0
        guard !sawDone else { throw PolishGenerationError.invalidStream }
        if format == .chatCompletions && payload == "[DONE]" { sawDone = true; return }
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil else { throw PolishGenerationError.invalidStream }
        if format == .claudeMessages {
            try appendClaudeEvent(object)
            return
        }
        let choices: [[String: Any]]
        if let value = object["choices"] {
            guard let decoded = value as? [[String: Any]] else { throw PolishGenerationError.invalidStream }
            choices = decoded
        } else {
            choices = [] // Some providers send usage-only accounting events.
        }
        guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return }
        guard choice["error"] == nil else { throw PolishGenerationError.invalidStream }
        let wasFinished = finishReason != nil
        if let value = choice["finish_reason"], !(value is NSNull) {
            guard let reason = value as? String else { throw PolishGenerationError.invalidStream }
            // OpenRouter repeats the terminal reason in its accounting chunk.
            guard finishReason == nil || finishReason == reason else { throw PolishGenerationError.invalidStream }
            finishReason = reason
            if reason != "stop" { throw PolishGenerationError.incompleteOutput }
        }
        let delta: [String: Any]
        if let value = choice["delta"], !(value is NSNull) {
            guard let decoded = value as? [String: Any] else { throw PolishGenerationError.invalidStream }
            delta = decoded
        } else {
            delta = [:]
        }
        if let value = delta["tool_calls"], !(value is NSNull) {
            guard let calls = value as? [Any], calls.isEmpty else { throw PolishGenerationError.invalidStream }
        }
        if let value = delta["function_call"], !(value is NSNull) {
            throw PolishGenerationError.invalidStream
        }
        if let value = delta["content"], !(value is NSNull) {
            // Unsupported content is not an empty chunk: dropping it could accept only a prefix.
            guard let content = value as? String else { throw PolishGenerationError.invalidStream }
            guard !wasFinished || content.isEmpty else { throw PolishGenerationError.invalidStream }
            try appendText(content)
        }
        // Never display or substitute reasoning/tool-call fields for the final body.
    }

    private mutating func appendText(_ content: String) throws {
        textByteCount += content.utf8.count
        guard textByteCount <= maximumBytes else { throw PolishGenerationError.incompleteOutput }
        text += content
    }

    private mutating func appendClaudeEvent(_ event: [String: Any]) throws {
        guard let type = event["type"] as? String else { throw PolishGenerationError.invalidStream }
        if type == "ping" { return }
        if type == "message_start" {
            guard !claudeMessageStarted else { throw PolishGenerationError.invalidStream }
            claudeMessageStarted = true
            return
        }
        guard claudeMessageStarted else { throw PolishGenerationError.invalidStream }
        switch type {
        case "content_block_start", "content_block_delta":
            guard finishReason == nil,
                  let block = event[type == "content_block_start" ? "content_block" : "delta"] as? [String: Any]
            else { throw PolishGenerationError.invalidStream }
            switch block["type"] as? String {
            case "text", "text_delta":
                guard let content = block["text"] as? String else { throw PolishGenerationError.invalidStream }
                try appendText(content)
            case "thinking", "redacted_thinking", "thinking_delta", "signature_delta": break
            default: throw PolishGenerationError.invalidStream
            }
        case "message_delta":
            guard let delta = event["delta"] as? [String: Any] else { throw PolishGenerationError.invalidStream }
            if let reason = delta["stop_reason"] as? String {
                guard reason == "end_turn" || reason == "stop_sequence" else { throw PolishGenerationError.incompleteOutput }
                finishReason = "stop"
            }
        case "message_stop": sawDone = true
        case "content_block_stop": break
        default: break // The Messages API can introduce additional informational events.
        }
    }
}

public struct PolishStreamClient: Sendable {
    private let session: URLSession
    public init(session: URLSession) { self.session = session }

    public func generate(
        urlRequest: URLRequest,
        budget: PolishGenerationBudget,
        outputPolicy: ModelStreamOutputPolicy = .rewrite,
        format: ModelStreamFormat = .chatCompletions,
        onProgress: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        try Task.checkCancellation()
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try await receive(urlRequest: urlRequest, budget: budget,
                                      outputPolicy: outputPolicy, format: format, onProgress: onProgress)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(budget.timeout))
                    throw PolishGenerationError.timedOut
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw CancellationError() }
                return result
            }
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let known = error as? PolishGenerationError { throw known }
            if (error as? URLError)?.code == .timedOut { throw PolishGenerationError.timedOut }
            throw PolishGenerationError.networkFailure
        }
    }

    private func receive(
        urlRequest: URLRequest,
        budget: PolishGenerationBudget,
        outputPolicy: ModelStreamOutputPolicy,
        format: ModelStreamFormat,
        onProgress: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        var request = urlRequest
        request.timeoutInterval = min(60, budget.timeout)
        let (bytes, response) = try await session.bytes(for: request)
        // End this connection on DONE, validation failure, or cancellation without affecting
        // any translation/completion sharing the session. Upstream billing is provider-specific.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw PolishGenerationError.invalidStream }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw PolishGenerationError.unauthorized
        case 402: throw PolishGenerationError.insufficientCredit
        case 429: throw PolishGenerationError.rateLimited
        default: throw PolishGenerationError.unavailable
        }
        guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true else {
            throw PolishGenerationError.invalidStream
        }
        var accumulator = PolishStreamAccumulator(maximumBytes: budget.maximumResponseBytes,
                                                  outputPolicy: outputPolicy, format: format)
        var lastPublished = ContinuousClock.now
        var publishedCount = 0
        // Preserve SSE event boundaries and split UTF-8 sequences explicitly.
        var lineBytes: [UInt8] = []
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte != 10 {
                lineBytes.append(byte)
                guard lineBytes.count <= budget.maximumResponseBytes else { throw PolishGenerationError.invalidStream }
                continue
            }
            if lineBytes.last == 13 { lineBytes.removeLast() }
            guard let line = String(bytes: lineBytes, encoding: .utf8) else { throw PolishGenerationError.invalidStream }
            lineBytes.removeAll(keepingCapacity: true)
            try accumulator.append(line: line)
            if accumulator.text.utf8.count > publishedCount,
               !accumulator.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               publishedCount == 0 || lastPublished.duration(to: .now) >= .milliseconds(100) {
                await onProgress(accumulator.text)
                lastPublished = .now
                publishedCount = accumulator.text.utf8.count
            }
            if accumulator.sawDone { break }
        }
        if !lineBytes.isEmpty {
            guard let line = String(bytes: lineBytes, encoding: .utf8) else { throw PolishGenerationError.invalidStream }
            try accumulator.append(line: line)
        }
        try Task.checkCancellation()
        let result = try accumulator.finish()
        await onProgress(result)
        return result
    }
}
