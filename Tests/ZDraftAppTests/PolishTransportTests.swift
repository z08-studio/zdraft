import Foundation
import XCTest
import ZDraftCore

@MainActor
final class PolishTransportTests: XCTestCase {
    func testMalformedChunksCannotTurnAPartialBodyIntoACompletedResult() throws {
        let malformedChunks = [
            #"{"choices":{"delta":{"content":"lost"}}}"#,
            #"{"choices":[{"delta":"lost"}]}"#,
            #"{"choices":[{"delta":{"content":[{"type":"text","text":"lost"}]}}]}"#,
            #"{"choices":[{"delta":{"content":{"text":"lost"}}}]}"#,
            #"{"choices":[{"delta":{"content":42}}]}"#,
            #"{"choices":[{"delta":{},"finish_reason":42}]}"#,
            #"{"choices":[{"delta":{"tool_calls":{}}}]}"#,
            #"{"choices":[{"delta":{"function_call":{"name":"rewrite"}}}]}"#,
        ]
        for chunk in malformedChunks {
            var accumulator = PolishStreamAccumulator()
            try appendEvent(#"{"choices":[{"delta":{"content":"Only the prefix"}}]}"#, to: &accumulator)
            XCTAssertThrowsError(try appendEvent(chunk, to: &accumulator), chunk) { error in
                XCTAssertEqual(error as? PolishGenerationError, .invalidStream)
            }
        }
    }

    func testNullContentAndAccountingChunksRemainValid() throws {
        var accumulator = PolishStreamAccumulator()
        for chunk in [
            #"{"choices":[{"delta":{"role":"assistant","content":null},"finish_reason":null}]}"#,
            #"{"choices":[{"delta":{"reasoning":"private reasoning"}}]}"#,
            #"{"choices":[{"delta":{"content":"Complete body"},"finish_reason":"stop"}]}"#,
            #"{"choices":[{"delta":null,"finish_reason":"stop"}],"usage":{}}"#,
            #"{"choices":[],"usage":{}}"#,
            #"{"usage":{}}"#,
            "[DONE]",
        ] {
            try appendEvent(chunk, to: &accumulator)
        }
        XCTAssertEqual(try accumulator.finish(), "Complete body")
    }

    func testCompletionPolicyPreservesSpacesAndAllowsACompletedAbstention() throws {
        for text in [" next week ", ""] {
            var accumulator = PolishStreamAccumulator(outputPolicy: .completion)
            let chunk = try JSONSerialization.data(withJSONObject: [
                "choices": [["delta": ["content": text], "finish_reason": "stop"]]
            ])
            try appendEvent(String(decoding: chunk, as: UTF8.self), to: &accumulator)
            try appendEvent("[DONE]", to: &accumulator)
            XCTAssertEqual(try accumulator.finish(), text)
        }
        var incomplete = PolishStreamAccumulator(outputPolicy: .completion)
        try appendEvent(#"{"choices":[{"delta":{"content":" next"}}]}"#, to: &incomplete)
        try appendEvent("[DONE]", to: &incomplete)
        XCTAssertThrowsError(try incomplete.finish()) { error in
            XCTAssertEqual(error as? PolishGenerationError, .incompleteOutput)
        }
    }

    func testEmptyDataLinesStillCountTowardTheEventLimit() throws {
        var accumulator = PolishStreamAccumulator(maximumBytes: 8)
        for _ in 0..<8 { try accumulator.append(line: "data:") }
        XCTAssertThrowsError(try accumulator.append(line: "data:")) { error in
            XCTAssertEqual(error as? PolishGenerationError, .invalidStream)
        }
    }

    func testAbsoluteDeadlineCancelsAnUnfinishedStream() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        var budget = try PolishGenerationBudget.cloud(messages: [], source: "synthetic", model: .geminiFlash)
        budget.timeout = 0.2
        let start = ContinuousClock.now
        do {
            _ = try await PolishStreamClient(session: session).generate(
                urlRequest: URLRequest(url: URL(string: "https://synthetic.invalid/stream")!),
                budget: budget, onProgress: { _ in }
            )
            XCTFail("An unterminated stream must time out")
        } catch let error as PolishGenerationError {
            XCTAssertEqual(error, .timedOut)
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }

    func testCancelDisconnectsWithoutWaitingForTheGenerationDeadline() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let budget = try PolishGenerationBudget.cloud(messages: [], source: "synthetic", model: .geminiFlash)
        let received = TransportProgress()
        let task = Task {
            try await PolishStreamClient(session: session).generate(
                urlRequest: URLRequest(url: URL(string: "https://synthetic.invalid/stream")!),
                budget: budget, onProgress: { text in await received.set(text) }
            )
        }
        for _ in 0..<100 where await received.text.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let preview = await received.text
        XCTAssertEqual(preview, "Partial 合成文本")
        let start = ContinuousClock.now
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must not yield a successful result") }
        catch is CancellationError {}
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StallingPolishProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func appendEvent(_ payload: String, to accumulator: inout PolishStreamAccumulator) throws {
        try accumulator.append(line: "data: \(payload)")
        try accumulator.append(line: "")
    }
}

private actor TransportProgress {
    var text = ""
    func set(_ value: String) { text = value }
}

private final class StallingPolishProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = Data("data: {\"choices\":[{\"delta\":{\"content\":\"Partial 合成文本\"}}]}\r\n\r\n".utf8)
        // Split in the middle of multi-byte text to exercise the actual URLSession stream parser.
        for byte in data { client?.urlProtocol(self, didLoad: Data([byte])) }
    }
    override func stopLoading() {}
}
