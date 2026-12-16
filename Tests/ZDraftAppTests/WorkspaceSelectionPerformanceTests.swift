import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class WorkspaceSelectionPerformanceTests: XCTestCase {
    func testBenchmarkSelectionAcross65MixedDraftsAnd12Sessions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "workspace-selection-benchmark-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        let collection = Self.makeCollection()
        try database.saveSourceDraftCollection(collection)

        let loadStart = ContinuousClock.now
        let store = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "no-drafts.json"))
        let loadMilliseconds = Self.milliseconds(since: loadStart)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.drafts.count, 65)
        XCTAssertEqual(store.sessions.count, 12)

        // Exercise persistence separately from the observable model, with no mounted
        // native editor. A fast model benchmark cannot rule out slow native layout.
        let orderedDrafts = Array(collection.drafts.dropFirst()) + collection.drafts.prefix(1)
        let orderedSessions = Array(collection.sessions.dropFirst()) + collection.sessions.prefix(1)
        var storeDraftTimes: [Double] = []
        for draft in orderedDrafts {
            let start = ContinuousClock.now
            let selected = store.selectDraft(id: draft.id)
            storeDraftTimes.append(Self.milliseconds(since: start))
            XCTAssertTrue(selected)
            XCTAssertEqual(store.selectedDraft?.text, draft.text)
        }
        var storeSessionTimes: [Double] = []
        for session in orderedSessions {
            let start = ContinuousClock.now
            let selected = store.selectSession(id: session.id)
            storeSessionTimes.append(Self.milliseconds(since: start))
            XCTAssertTrue(selected)
            XCTAssertEqual(store.selectedSessionID, session.id)
        }

        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let engine = SelectionBenchmarkEngine()
        let modelStart = ContinuousClock.now
        let editor = EditorViewModel(configStore: config, sourceDraftStore: store,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
        let modelMilliseconds = Self.milliseconds(since: modelStart)
        var modelDraftTimes: [Double] = []
        for draft in orderedDrafts {
            let start = ContinuousClock.now
            let selected = editor.selectSourceDraft(draft.id)
            modelDraftTimes.append(Self.milliseconds(since: start))
            XCTAssertTrue(selected)
            XCTAssertEqual(editor.selectedSourceDraftID, draft.id)
            XCTAssertEqual(editor.inputText, draft.text)
        }
        var modelSessionTimes: [Double] = []
        for session in orderedSessions {
            let start = ContinuousClock.now
            editor.selectSourceSession(session.id)
            modelSessionTimes.append(Self.milliseconds(since: start))
            XCTAssertEqual(editor.selectedSourceSessionID, session.id)
            XCTAssertEqual(editor.inputText, store.selectedDraft?.text)
        }
        XCTAssertNil(store.lastError)
        XCTAssertEqual(try database.loadSourceDraftCollection(), store.collection)

        print("Workspace selection benchmark: synthetic drafts=65 sessions=12 "
            + "source_characters=\(collection.drafts.reduce(0) { $0 + $1.text.count }) "
            + "store_load_ms=\(Self.formatted(loadMilliseconds)) model_init_ms=\(Self.formatted(modelMilliseconds))")
        report(storeDraftTimes, label: "store_draft")
        report(storeSessionTimes, label: "store_session")
        report(modelDraftTimes, label: "model_draft")
        report(modelSessionTimes, label: "model_session")
    }

    private func report(_ samples: [Double], label: String) {
        let sorted = samples.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
        print("Workspace selection \(label): samples=\(samples.count) "
            + "median_ms=\(Self.formatted(sorted[sorted.count / 2])) "
            + "p95_ms=\(Self.formatted(p95)) max_ms=\(Self.formatted(sorted.last ?? 0))")
        // Leave headroom for busy development machines while catching repeated visible stalls.
        XCTAssertLessThan(p95, 250, "\(label) repeatedly blocks selection for a small workspace")
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
    }

    private static func formatted(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func makeCollection() -> SourceDraftCollection {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let sessions = (0..<12).map { index in
            DraftSession(createdAt: date, updatedAt: date, customTitle: "Benchmark session \(index + 1)")
        }
        let paragraph = "这是一段用于性能测试的虚构草稿。保持段落、数字 18,000 和技术名称 API 不变。 "
            + "This synthetic paragraph exercises multilingual writing, translation, and editing.\n\n"
        let drafts = (0..<65).map { index in
            SourceDraft(sessionID: sessions[index % sessions.count].id,
                text: "Synthetic draft \(index + 1)\n\n"
                    + String(repeating: paragraph, count: [1, 4, 12, 40, 2][index % 5]),
                createdAt: date, updatedAt: date)
        }
        return SourceDraftCollection(selectedDraftID: drafts[0].id, drafts: drafts,
            sessions: sessions, selectedSessionID: sessions[0].id)
    }
}

private struct SelectionBenchmarkEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw PolishGenerationError.unavailable
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw PolishGenerationError.unavailable
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
