import AppKit
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class PolishFlowTests: XCTestCase {
    /// Opt-in paid smoke, fed through a private stdin pipe. Normal test runs never read a key
    /// or call a provider. Uses only authored synthetic text and an isolated draft/config store.
    func testLiveCloudResultAppliesAndCanBeCopiedAndUndone() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZDRAFT_LIVE_POLISH"] == "1")
        let keyData = try XCTUnwrap(FileHandle.standardInput.readToEnd())
        let key = try XCTUnwrap(String(data: keyData, encoding: .utf8))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw PolishGenerationError.missingAPIKey }
        let engine = OpenRouterPolishEngine {
            PolishCloudConnection(model: .geminiFlash, apiKey: key)
        }
        let fixture = try PolishFixture(cloudEngineOverride: engine)
        let original = "这个周末先别搬不是不搬了是物业还没有确认电梯能不能用等他们确认以后再定时间纸箱可以先买但是别买太多我们已经有六个大箱子了\n\n还有，书先不要。打包我周五还要找两本参考书衣服可以先收起来。"
        fixture.editor.inputText = original
        let messages = PromptBuilder.inputPolishMessages(request: PolishRequest(
            source: SourceSnapshot(draftID: UUID(), text: original)))
        let budget = try PolishGenerationBudget.cloud(messages: messages, source: original, model: .geminiFlash)
        print("Live synthetic Polish estimated maximum cost: \(budget.estimatedMaximumCost ?? 0)")
        let start = ContinuousClock.now
        fixture.editor.polishInput()
        for _ in 0..<1400 where fixture.editor.isPolishingInput { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(fixture.editor.isPolishingInput)
        let result = fixture.editor.inputText
        XCTAssertNotEqual(result, original, fixture.editor.polishStatusMessage ?? "No completed result")
        fixture.editor.copyDraft()
        XCTAssertEqual(fixture.clipboard.values.last, result)
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
        let duration = start.duration(to: .now)
        let elapsed = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        print("Live synthetic Polish click-to-copy: \(elapsed) seconds")
        print("Live synthetic Polish result: \(result)")
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, original)
    }

    func testCloudAppliesOnlyCompletedResultAndUndoRestoresOriginal() async throws {
        let fixture = try PolishFixture()
        let original = "这件事很重要。再说一遍，这件事很重要。"
        let polished = "这件事很重要。"
        fixture.editor.inputText = original
        var replacementCount = 0
        fixture.editor.applyPolishedText = { [weak editor = fixture.editor] draftID, expected, replacement in
            guard let editor else { return false }
            XCTAssertEqual(draftID, editor.selectedSourceDraftID)
            XCTAssertEqual(expected, original)
            replacementCount += 1
            editor.inputText = replacement
            return true
        }
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.preview("这件事")
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertTrue(fixture.editor.isPolishingInput)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertEqual(replacementCount, 0)
        fixture.editor.copyDraft()
        XCTAssertEqual(fixture.clipboard.values.last, original)
        await fixture.cloud.finish(polished)
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, polished)
        XCTAssertEqual(replacementCount, 1)
        XCTAssertEqual(fixture.usage.statistics.dailyActivity.reduce(0) { $0 + $1.polishApplications }, 1)
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
        XCTAssertEqual(fixture.editor.polishStatusMessage, "Polished.")
        await fixture.cloud.preview("迟到的部分结果")
        XCTAssertEqual(fixture.editor.inputText, polished)
        XCTAssertEqual(replacementCount, 1)
        XCTAssertEqual(fixture.snapshots.loadSnapshots().map(\.text), [original, polished])
        XCTAssertEqual(fixture.snapshots.loadSnapshots().map(\.reason), [.beforePolish, .afterPolishApply])
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertEqual(fixture.snapshots.loadSnapshots().last?.reason, .afterPolishUndo)
        XCTAssertEqual(fixture.usage.statistics.dailyActivity.reduce(0) { $0 + $1.polishApplications }, 1,
                       "Undo and late callbacks must not remove or duplicate a delivered application")
    }

    func testCancellationKeepsOriginalAndIgnoresLateProgressAndResult() async throws {
        let fixture = try PolishFixture()
        let original = "请整理，整理这段文字。"
        fixture.editor.inputText = original
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.cancelPolish()
        await fixture.cloud.preview("迟到的预览")
        await fixture.cloud.finish("迟到的结果")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertEqual(fixture.editor.polishStatusMessage, "Canceled. Your original is unchanged.")
        XCTAssertTrue(fixture.usage.statistics.dailyActivity.allSatisfy { $0.polishApplications == 0 })
    }

    func testPolishUndoProtectsLaterEditsAndTracksLatestAppliedResult() async throws {
        let fixture = try PolishFixture()
        let editor = fixture.editor
        let original = "Please improve this draft draft."
        let polished = "Please improve this draft."
        editor.inputText = original
        editor.polishInput()
        try await fixture.waitForRequest()
        XCTAssertFalse(editor.canUndoAppliedPolish)
        await fixture.cloud.finish(polished)
        try await fixture.waitForCompletion()
        XCTAssertEqual(editor.inputText, polished)

        // Moving the same editor between windows may repeat its binding value.
        editor.inputText = polished
        XCTAssertTrue(editor.canUndoAppliedPolish)
        editor.inputText += " Add this detail."
        let edited = editor.inputText
        XCTAssertFalse(editor.canUndoAppliedPolish)
        editor.undoAppliedPolish()
        XCTAssertEqual(editor.inputText, edited)

        editor.polishInput()
        try await fixture.waitForRequest(count: 2)
        await fixture.cloud.fail(.timedOut)
        try await fixture.waitForCompletion()
        XCTAssertEqual(editor.inputText, edited)
        XCTAssertFalse(editor.canUndoAppliedPolish)

        editor.polishInput()
        try await fixture.waitForRequest(count: 3)
        await fixture.cloud.finish("Please improve this draft and add this detail.")
        try await fixture.waitForCompletion()
        XCTAssertEqual(editor.inputText, "Please improve this draft and add this detail.")
        XCTAssertTrue(editor.canUndoAppliedPolish)
        editor.undoAppliedPolish()
        XCTAssertEqual(editor.inputText, edited)
        XCTAssertFalse(editor.canUndoAppliedPolish)
    }

    func testRecoveryPreservesEditsAndArchiveCreatesNoNewWritingMemory() throws {
        let fixture = try PolishFixture()
        let editor = fixture.editor
        let originalID = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.inputText = "First version"
        editor.clearInput()
        let snapshot = try XCTUnwrap(fixture.snapshots.loadSnapshots().first)
        XCTAssertEqual(snapshot.text, "First version")
        editor.inputText = "Current edits"
        let copyID = try XCTUnwrap(editor.createDraftFromSavedText(snapshot.text))
        XCTAssertNotEqual(copyID, originalID)
        XCTAssertEqual(editor.inputText, "First version")
        XCTAssertEqual(editor.sourceDrafts.first(where: { $0.id == originalID })?.text, "Current edits")
        editor.archiveSourceDraft(copyID)
        editor.archiveSourceSession(try XCTUnwrap(editor.selectedSourceSessionID))
        fixture.memory.reload()
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
        XCTAssertEqual(editor.archivedMessageCount, 2)
        XCTAssertEqual(fixture.snapshots.loadSnapshots().first?.text, "First version")
    }

    func testPolishQuickUndoClearsOnUnchangedResultAndDraftSwitch() async throws {
        let fixture = try PolishFixture()
        let editor = fixture.editor
        editor.inputText = "The original draft draft."
        editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("The original draft.")
        try await fixture.waitForCompletion()
        XCTAssertTrue(editor.canUndoAppliedPolish)
        editor.polishInput()
        try await fixture.waitForRequest(count: 2)
        await fixture.cloud.finish(editor.inputText)
        try await fixture.waitForCompletion()
        XCTAssertEqual(editor.inputText, "The original draft.")
        XCTAssertFalse(editor.canUndoAppliedPolish)

        editor.polishInput()
        try await fixture.waitForRequest(count: 3)
        await fixture.cloud.finish("The final draft.")
        try await fixture.waitForCompletion()
        XCTAssertTrue(editor.canUndoAppliedPolish)
        let firstID = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.createSourceDraft()
        XCTAssertFalse(editor.canUndoAppliedPolish)
        editor.selectSourceDraft(firstID)
        XCTAssertEqual(editor.inputText, "The final draft.")
        XCTAssertFalse(editor.canUndoAppliedPolish)
    }

    func testCancelBeforeTaskStartsDoesNotLeaveCopyDisabled() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "还没有开始的整理。"
        fixture.editor.polishInput()
        fixture.editor.cancelPolish()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(fixture.editor.isPolishingInput)
        let calls = await fixture.cloud.count
        XCTAssertEqual(calls, 0)
        fixture.editor.copyDraft()
        XCTAssertEqual(fixture.clipboard.values.last, "还没有开始的整理。")
    }

    func testSourceAndPreferenceChangesInvalidateRequests() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "原来的草稿。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.inputText = "我已编辑原文。"
        await fixture.cloud.finish("旧结果")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertEqual(fixture.editor.inputText, "我已编辑原文。")
        fixture.editor.polishInput()
        try await fixture.waitForRequest(count: 2)
        fixture.config.configuration.writingPreferences = "Use shorter paragraphs."
        await fixture.cloud.preview("来自旧模型")
        await fixture.cloud.finish("来自旧模型")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertFalse(fixture.editor.isPolishingInput)
    }

    func testTimeoutTruncationAndMismatchedIDsNeverBecomeNoChanges() async throws {
        for error in [PolishGenerationError.timedOut, .incompleteOutput, .unauthorized] {
            let fixture = try PolishFixture()
            fixture.editor.inputText = "请整理这个想法。"
            fixture.editor.polishInput()
            try await fixture.waitForRequest()
            await fixture.cloud.preview("一半")
            await fixture.cloud.fail(error)
            try await fixture.waitForCompletion()
            XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
            XCTAssertEqual(fixture.editor.polishStatusTone, .warning)
            XCTAssertTrue(fixture.editor.canRetryPolish)
            XCTAssertEqual(fixture.editor.inputText, "请整理这个想法。")
            XCTAssertNotEqual(fixture.editor.polishStatusMessage, "No changes needed.")
            XCTAssertTrue(fixture.usage.statistics.dailyActivity.allSatisfy { $0.polishApplications == 0 })
        }
        let fixture = try PolishFixture()
        fixture.editor.inputText = "Run `swift build` now."
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("Run `swift build` today.", mismatchedID: true)
        try await fixture.waitForCompletion()
        XCTAssertTrue(fixture.editor.canRetryPolish)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
    }

    func testEmptyCompletedResultNeverReplacesSource() async throws {
        let fixture = try PolishFixture()
        let original = "请整理这个想法。"
        fixture.editor.inputText = original
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("   ")
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertTrue(fixture.editor.canRetryPolish)
        XCTAssertEqual(fixture.editor.polishStatusMessage, PolishResultValidationError.emptyPolishedText.localizedDescription)
    }

    func testTechnicalChangesAndLargeDeduplicationApplyWithVisibleCuesAndUndo() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "运行 `swift build`。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("运行 `swift test`。")
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, "运行 `swift test`。")
        XCTAssertEqual(fixture.editor.polishStatusTone, .warning)
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
        XCTAssertFalse(fixture.editor.canRetryPolish)
        fixture.editor.copyDraft()
        XCTAssertEqual(fixture.clipboard.values.last, "运行 `swift test`。")
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, "运行 `swift build`。")
        let repetitive = String(repeating: "运行 `swift build`。", count: 20)
        fixture.editor.inputText = repetitive
        fixture.editor.polishInput()
        try await fixture.waitForRequest(count: 2)
        await fixture.cloud.finish("运行 `swift build`。")
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, "运行 `swift build`。")
        XCTAssertEqual(fixture.editor.polishStatusTone, .warning)
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, repetitive)
    }

    func testProviderAccessChangeCancelsPendingGenerationAndIgnoresLateResult() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "请整理，整理。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false)
        await fixture.cloud.finish("请整理。")
        try await fixture.waitForCompletion()
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertEqual(fixture.editor.inputText, "请整理，整理。")
    }

    func testSignedOutWritingStaysEditableWithoutStartingAI() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "这条本地草稿需要保留。"
        fixture.editor.refreshProviderAccess(
            canPolish: false, canTranslate: false,
            statusMessage: "Sign in to use AI."
        )
        fixture.editor.polishInput()
        fixture.editor.translate()
        try await Task.sleep(for: .milliseconds(20))
        let calls = await fixture.cloud.count
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertFalse(fixture.editor.isLoading)
        XCTAssertEqual(fixture.editor.writingAccessMessage, "Sign in to use AI.")
        fixture.editor.copyDraft()
        XCTAssertEqual(fixture.clipboard.values.last, "这条本地草稿需要保留。")
    }

    func testCompletionCapacityChangeKeepsPendingPolishRunning() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "请整理，整理。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.refreshProviderAccess(canPolish: true, canTranslate: true)
        XCTAssertTrue(fixture.editor.isPolishingInput)
        await fixture.cloud.finish("请整理。")
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, "请整理。")
    }

    func testNewSessionWithSamePermissionsRejectsPreviousPolishResult() async throws {
        let fixture = try PolishFixture()
        fixture.editor.refreshProviderAccess(canPolish: true, canTranslate: true,
                                            connectionRevision: UUID())
        fixture.editor.inputText = "请整理，整理。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.refreshProviderAccess(canPolish: true, canTranslate: true,
                                            connectionRevision: UUID())
        XCTAssertFalse(fixture.editor.isPolishingInput)
        await fixture.cloud.finish("请整理。")
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, "请整理，整理。")
    }

    func testMembershipExpiryKeepsAppliedPolishAvailableToCopyAndUndo() async throws {
        let fixture = try PolishFixture()
        let original = "请整理，整理这段文字。"
        fixture.editor.inputText = original
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("请整理这段文字。")
        try await fixture.waitForCompletion()
        fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false)
        XCTAssertEqual(fixture.editor.inputText, "请整理这段文字。")
        fixture.editor.copyDraft()
        XCTAssertEqual(fixture.clipboard.values.last, "请整理这段文字。")
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, original)
    }

    func testAutomaticApplyNeverRecordsPositiveAcceptanceOrManualCorrectionLearning() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "支持多个窗口支持固定标签快捷键要好用"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("支持跨窗口管理和固定标签，并提供好用的快捷键。")
        try await fixture.waitForCompletion()
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
        XCTAssertTrue(fixture.usage.statistics.dailyActivity.allSatisfy { $0.polishAccepts == 0 })
        fixture.editor.inputText += "还可以自定义快捷键。"
        try await Task.sleep(for: .milliseconds(2100))
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty, "Automatic adoption is not an accepted editing baseline")
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish, "Later typing must not be discarded by the quick Undo action")
    }

    func testUnchangedResultDoesNotCreateAnUndoActionOrAcceptance() async throws {
        let fixture = try PolishFixture()
        let original = "这段文字已经清楚。"
        fixture.editor.inputText = original
        fixture.editor.applyPolishedText = { _, _, _ in
            XCTFail("An unchanged result must not enter the native undo stack")
            return false
        }
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish(original)
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertEqual(fixture.editor.polishStatusMessage, "No changes needed.")
        XCTAssertTrue(fixture.usage.statistics.dailyActivity.allSatisfy { $0.polishApplications == 0 })
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
    }

    func testDeclinedNativeReplacementNeverFallsBackToOverwritingSource() async throws {
        let fixture = try PolishFixture()
        let original = "正在编辑，编辑这条草稿。"
        fixture.editor.inputText = original
        fixture.editor.applyPolishedText = { _, _, _ in false }
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish("正在编辑这条草稿。")
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertTrue(fixture.editor.canRetryPolish)
        XCTAssertEqual(fixture.snapshots.loadSnapshots().count, 1)
        XCTAssertTrue(fixture.usage.statistics.dailyActivity.allSatisfy { $0.polishApplications == 0 })
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
    }

    func testQuickUndoUsesNativeHookAndKeepsItsStateIfCompositionDefersUndo() async throws {
        let fixture = try PolishFixture()
        let original = "整理，整理这条消息。"
        let polished = "整理这条消息。"
        fixture.editor.inputText = original
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        await fixture.cloud.finish(polished)
        try await fixture.waitForCompletion()
        var canRestore = false
        var undoCalls = 0
        fixture.editor.undoPolishedText = { [weak editor = fixture.editor] draftID, expected, replacement in
            guard let editor else { return false }
            XCTAssertEqual(draftID, editor.selectedSourceDraftID)
            XCTAssertEqual(expected, polished)
            XCTAssertEqual(replacement, original)
            undoCalls += 1
            guard canRestore else { return false }
            editor.inputText = replacement
            return true
        }
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(undoCalls, 1)
        XCTAssertEqual(fixture.editor.inputText, polished)
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
        canRestore = true
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(undoCalls, 2)
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        fixture.memory.reload()
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
    }

    func testLateCanceledResultCannotReplaceOrFinishNewerRequest() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "第一条草稿。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.inputText = "第二条草稿，草稿。"
        fixture.editor.polishInput()
        try await fixture.waitForRequest(count: 2)
        await fixture.cloud.finish("旧结果", requestIndex: 0)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(fixture.editor.isPolishingInput)
        XCTAssertEqual(fixture.editor.inputText, "第二条草稿，草稿。")
        await fixture.cloud.finish("第二条草稿。", requestIndex: 1)
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, "第二条草稿。")
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
    }

    func testSwitchingDraftRejectsLateResultEvenWhenSourceTextMatches() async throws {
        let fixture = try PolishFixture()
        let original = "整理，整理这段文字。"
        fixture.editor.inputText = original
        let firstID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.editor.createSourceDraft()
        XCTAssertNotEqual(fixture.editor.selectedSourceDraftID, firstID)
        fixture.editor.inputText = original
        await fixture.cloud.finish("整理这段文字。")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(fixture.editor.inputText, original)
        XCTAssertEqual(fixture.editor.sourceDrafts.first(where: { $0.id == firstID })?.text, original)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
    }

    func testCloudDoesNotSendLegacyWritingMemoryRecords() async throws {
        let fixture = try PolishFixture()
        fixture.memory.record(WritingMemoryRecord(scene: .editorAccept,
            originalText: "Alpha release needs testing", finalText: "Alpha release PRIVATE_HISTORY", outcome: .accepted))
        fixture.config.configuration.writingPreferences = "Use natural paragraphs."
        fixture.editor.inputText = "Alpha release needs testing testing"
        XCTAssertFalse(fixture.memory.relevantExamples(for: fixture.editor.inputText).isEmpty)
        fixture.editor.polishInput()
        let engine = fixture.cloud
        for _ in 0..<200 where await engine.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let captured = await engine.lastRequest
        let request = try XCTUnwrap(captured)
        XCTAssertTrue(request.historyExamples.isEmpty)
        XCTAssertTrue(request.personalTerms.isEmpty)
        XCTAssertTrue(request.terminologyEvidence.isEmpty)
        XCTAssertEqual(request.writingPreferences, "Use natural paragraphs.")
        await engine.finish("Alpha release needs testing.")
        try await fixture.waitForCompletion()
    }

    func testCredentialsInPreferencesNeverReachCloud() async throws {
        let fixture = try PolishFixture()
        fixture.config.configuration.writingPreferences = "sk-or-v1-synthetic-not-a-real-key"
        fixture.editor.inputText = "请整理这条合成消息。"
        fixture.editor.polishInput()
        try await Task.sleep(for: .milliseconds(20))
        let cloudCalls = await fixture.cloud.count
        XCTAssertEqual(cloudCalls, 0)
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertEqual(fixture.editor.polishStatusMessage, PolishGenerationError.credentialInPreferences.localizedDescription)
    }

    func testNativeSourceStaysEditableAndTypingCancelsPendingRewrite() async throws {
        let fixture = try PolishFixture()
        fixture.editor.inputText = "整理整理这段文字"
        let state = DraftDocumentState()
        let host = NSHostingView(rootView: DraftDocumentEditor(viewModel: fixture.editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let source = state.sections(for: try XCTUnwrap(fixture.editor.selectedSourceDraftID)).sourceEditor
        try await Task.sleep(for: .milliseconds(30))
        window.makeFirstResponder(source)
        XCTAssertTrue(window.firstResponder === source)
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(source.isEditable)
        XCTAssertTrue(source.isSelectable)
        XCTAssertTrue(window.firstResponder === source)
        source.insertText("我继续写。", replacementRange: NSRange(location: (source.string as NSString).length, length: 0))
        XCTAssertFalse(fixture.editor.isPolishingInput)
        let edited = source.string
        await fixture.cloud.finish("整理这段文字。")
        try await fixture.waitForCompletion()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(fixture.editor.inputText, edited)
        XCTAssertEqual(source.string, edited)
        XCTAssertTrue(window.firstResponder === source)
    }

    func testPolishAndNativeUndoKeepReadingPositionWithBottomSpace() async throws {
        let fixture = try PolishFixture()
        let original = String(repeating: "Please review the draft and send your comments when ready.\n", count: 40)
        let polished = String(repeating: "Please review this draft and send your comments when ready.\n", count: 60)
        fixture.editor.inputText = original
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let source = try XCTUnwrap(sourceEditors(in: host).first)
        let document = try XCTUnwrap(draftDocument(containing: source))
        let scroll = try XCTUnwrap(source.enclosingScrollView as? DraftSessionScrollView)
        window.makeFirstResponder(source)
        scroll.positionState?.userDidScroll()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 260))
        scroll.reflectScrolledClipView(scroll.contentView)
        let position = scroll.contentView.bounds.minY
        let sourceTop = document.convert(document.bounds, to: scroll.documentView).minY
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(document.convert(document.bounds, to: scroll.documentView).minY, sourceTop, accuracy: 1,
                       "The progress state must not insert a row above the document")
        await fixture.cloud.finish(polished)
        try await fixture.waitForCompletion()
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(16))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(scroll.contentView.bounds.minY, position, accuracy: 1,
                           "Full-text replacement must not reveal the new end-of-text caret")
        }
        XCTAssertEqual(document.sections.bounds.maxY - source.frame.maxY, MessageEditorLayout.bodyBottomInset, accuracy: 1)
        XCTAssertEqual(source.string, polished)
        XCTAssertTrue(window.firstResponder === source)
        source.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(source.string, original)
        XCTAssertEqual(scroll.contentView.bounds.minY, position, accuracy: 1)
        source.undoManager?.redo()
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(source.string, polished)
        XCTAssertEqual(scroll.contentView.bounds.minY, position, accuracy: 1)
        try writeSnapshot(host, name: "polish-long-reading-position")
    }

    func testCloudPolishSettingsAndAppliedResultRenderInLightAndDark() async throws {
        defer { ZDraftAppearance.shared.apply(mode: .system) }
        for mode in [AppAppearanceMode.light, .dark] {
            let fixture = try PolishFixture()
            fixture.config.configuration.appearanceMode = mode
            ZDraftAppearance.shared.apply(mode: mode)
            let original = "这次调整有两点，第一，保留原意。保留原意很重要。第二，整理表达。"
            let polished = "这次调整有两点：\n\n1. 保留原意。\n2. 整理表达。"
            fixture.editor.inputText = original
            // The same mounted editor must own the native transaction from generation
            // through completion. Recreating snapshot hosts would leave a dead undo hook.
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let source = try XCTUnwrap(sourceEditors(in: host).first)
            window.makeFirstResponder(source)
            XCTAssertTrue(window.firstResponder === source)
            XCTAssertEqual(source.string, original)

            fixture.editor.polishInput()
            try await fixture.waitForRequest()
            await fixture.cloud.preview("这次调整有两点：")
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(source.string, original)
            XCTAssertTrue(source.isEditable)
            XCTAssertTrue(window.firstResponder === source)
            try writeSnapshot(host, name: "polish-stream-\(mode.rawValue)")

            await fixture.cloud.finish(polished)
            try await fixture.waitForCompletion()
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(fixture.editor.inputText, polished)
            XCTAssertEqual(source.string, polished)
            XCTAssertTrue(sourceEditors(in: host).first === source)
            XCTAssertTrue(window.firstResponder === source)
            XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
            XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
            XCTAssertEqual(fixture.editor.polishStatusMessage, "Polished.")
            try writeSnapshot(host, name: "polish-applied-\(mode.rawValue)")

            let settings = SettingsView(configStore: fixture.config, usageStatisticsStore: fixture.usage,
                editorViewModel: fixture.editor, initialTab: .polish)
            try snapshot(settings, name: "polish-settings-\(mode.rawValue)", size: NSSize(width: 900, height: 680))
            XCTAssertEqual(ZDraftAppearance.shared.mode, mode, "Settings must render the requested test appearance")
        }
    }

    private func sourceEditors(in view: NSView) -> [DocumentSectionTextView] {
        guard !view.isHidden else { return [] }
        return (view as? DocumentSectionTextView).map { [$0] }
            ?? view.subviews.flatMap { sourceEditors(in: $0) }
    }

    private func snapshot<V: View>(_ view: V, name: String, size: NSSize) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.width, 0)
        try writeSnapshot(host, name: name)
    }

    private func writeSnapshot(_ host: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] else { return }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: name + ".png"))
    }
}

@MainActor
private final class PolishFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "polish-flow-\(UUID())")
    let cloud = ControlledPolishEngine()
    let auxiliary = ControlledPolishEngine()
    let config: ConfigStore
    let editor: EditorViewModel
    let usage: UsageStatisticsStore
    let clipboard = CapturedPolishClipboard()
    let memory: WritingMemoryStore
    let snapshots: DraftSnapshotStore

    init(cloudEngineOverride: (any WritingEditing)? = nil) throws {
        config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        memory = WritingMemoryStore(database: database)
        snapshots = DraftSnapshotStore(database: database)
        let drafts = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "no-drafts.json"))
        XCTAssertTrue(drafts.createSession())
        _ = try XCTUnwrap(drafts.selectedDraftID)
        usage = UsageStatisticsStore(database: database, legacyFileURL: directory.appending(path: "no-usage.json"))
        editor = EditorViewModel(configStore: config, sourceDraftStore: drafts, draftSnapshotStore: snapshots,
            polishEngine: cloudEngineOverride ?? cloud,
            translationEngine: auxiliary, usageStatisticsStore: usage,
            clipboardWriter: { [clipboard] text in clipboard.values.append(text) })
    }

    func waitForRequest(count: Int = 1) async throws {
        for _ in 0..<200 {
            if await cloud.count >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func waitForCompletion() async throws {
        for _ in 0..<200 {
            if !editor.isPolishingInput { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
private final class CapturedPolishClipboard {
    var values: [String] = []
}

private actor ControlledPolishEngine: WritingEngine, TranslationEngine {
    private var requests: [WritingEditRequest] = []
    private var continuations: [Int: CheckedContinuation<WritingEditResult, Error>] = [:]
    private var progress: (@Sendable (String) async -> Void)?
    var count: Int { requests.count }
    var lastRequest: WritingEditRequest? { requests.last }

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        try await edit(request, onProgress: { _ in })
    }

    func edit(_ request: WritingEditRequest, onProgress: @escaping @Sendable (String) async -> Void) async throws -> WritingEditResult {
        requests.append(request)
        progress = onProgress
        let index = requests.count - 1
        return try await withCheckedThrowingContinuation { continuations[index] = $0 }
    }

    func preview(_ text: String) async { await progress?(text) }
    func review(_ analysis: String) throws {
        let request = requests[requests.count - 1]
        let result = try PolishReview.analyze(analysis, for: request)
        continuations.removeValue(forKey: requests.count - 1)?.resume(returning:
            WritingEditResult(requestID: request.requestID, text: request.source.text, review: result))
    }
    func finish(_ text: String, mismatchedID: Bool = false, requestIndex: Int? = nil) {
        let index = requestIndex ?? requests.count - 1
        continuations.removeValue(forKey: index)?.resume(returning: WritingEditResult(
            requestID: mismatchedID ? UUID() : requests[index].requestID, text: text))
    }
    func fail(_ error: PolishGenerationError) {
        continuations.removeValue(forKey: requests.count - 1)?.resume(throwing: error)
    }
    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish() } }
    func translate(_ request: TranslationRequest) async throws -> TranslationResult { throw PolishGenerationError.unavailable }
}

extension PolishFlowTests {
    private static let reviewDraft = "用瑞森德发邮件，子草稿的通知先等等。"
    private static let reviewResponse = """
    {"corrections":[],"questions":[{"original":"子草稿","choices":["zdraft","Z Draft"]},{"original":"瑞森德","choices":["Resend"]}]}
    """

    private func startReview(_ fixture: PolishFixture) async throws -> PolishReviewSession {
        fixture.editor.inputText = Self.reviewDraft
        XCTAssertNil(fixture.editor.polishReview)
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        try await fixture.cloud.review(Self.reviewResponse)
        try await fixture.waitForCompletion()
        XCTAssertEqual(fixture.editor.inputText, Self.reviewDraft)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        return try XCTUnwrap(fixture.editor.polishReview)
    }

    func testReviewConfirmUsesOnlyChosenTermsAndRequiresOptInToRemember() async throws {
        let f = try PolishFixture()
        let editor = f.editor
        var session = try await startReview(f)
        XCTAssertEqual(session.rows.map(\.value), ["瑞森德","子草稿"])
        XCTAssertTrue(session.rows.allSatisfy { !$0.remember })
        session.rows[0].selection = "Resend"
        session.rows[0].remember = true
        session.rows[1].selection = nil
        session.rows[1].custom = "zDraft"
        editor.updatePolishReview(session)
        XCTAssertTrue(f.config.configuration.polishVocabulary.isEmpty)
        editor.confirmPolishReview(id: session.id)
        try await f.waitForRequest(count: 2)
        let last = await f.cloud.lastRequest
        let req = try XCTUnwrap(last)
        XCTAssertEqual(req.source.text, "用Resend发邮件，zDraft的通知先等等。")
        XCTAssertEqual(req.reviewedTerms, ["Resend","zDraft"])
        XCTAssertEqual(f.config.configuration.polishVocabulary.map(\.term), ["Resend"])
        XCTAssertEqual(f.config.configuration.polishVocabulary.first?.aliases, ["瑞森德"])
        XCTAssertEqual(editor.inputText, Self.reviewDraft)
        await f.cloud.finish("用 Resend 发邮件。zDraft 的通知先等等。")
        try await f.waitForCompletion()
        XCTAssertEqual(editor.inputText,"用 Resend 发邮件。zDraft 的通知先等等。")
        XCTAssertNil(editor.polishReview)
        editor.undoAppliedPolish()
        XCTAssertEqual(editor.inputText, Self.reviewDraft)
    }

    func testRecentDraftChoiceAndAutomaticPunctuationApplyAsOneUndoableChange() async throws {
        let fixture = try PolishFixture()
        let editor = fixture.editor
        let draftID = try XCTUnwrap(editor.selectedSourceDraftID)
        let original = "帮我用 Cloud 核对这封邮件。明天发可以吗"
        fixture.snapshots.record(draftID: draftID, text: "帮我用 Claude 核对这封邮件。", reason: .beforePolish)
        editor.inputText = original
        editor.polishInput()
        try await fixture.waitForRequest()
        try await fixture.cloud.review(#"{"corrections":[{"original":"明天发可以吗","replacement":"明天发，可以吗？"}],"questions":[]}"#)
        try await fixture.waitForCompletion()
        var review = try XCTUnwrap(editor.polishReview)
        XCTAssertEqual(review.rows.first?.item.choices, ["Claude"])
        review.rows[0].selection = "Claude"
        editor.updatePolishReview(review)
        editor.confirmPolishReview(id: review.id)
        try await fixture.waitForRequest(count: 2)
        let final = await fixture.cloud.lastRequest
        let expected = "帮我用 Claude 核对这封邮件。明天发，可以吗？"
        XCTAssertEqual(editor.inputText, original)
        XCTAssertEqual(final?.source.text, expected)
        XCTAssertEqual(final?.reviewedTerms, ["Claude"])
        XCTAssertEqual(final?.polishContext.earlierWording, [])
        await fixture.cloud.finish(expected)
        try await fixture.waitForCompletion()
        XCTAssertEqual(editor.inputText, expected)
        editor.undoAppliedPolish()
        XCTAssertEqual(editor.inputText, original)
        XCTAssertEqual(fixture.snapshots.loadSnapshots().filter { $0.reason == .afterPolishApply }.count, 1)
    }

    func testSkipLocksOriginalSpellingsAndRejectedFinalKeepsSource() async throws {
        let f = try PolishFixture()
        var session = try await startReview(f)
        session.rows[0].selection = "Resend"
        session.rows[0].remember = true
        f.editor.updatePolishReview(session)
        f.editor.confirmPolishReview(id: session.id, skip: true)
        try await f.waitForRequest(count: 2)
        let req = await f.cloud.lastRequest
        XCTAssertEqual(req?.source.text, Self.reviewDraft)
        XCTAssertEqual(req?.reviewedTerms, ["瑞森德","子草稿"])
        XCTAssertTrue(f.config.configuration.polishVocabulary.isEmpty)
        await f.cloud.finish("用 Resend 发邮件。")
        try await f.waitForCompletion()
        XCTAssertEqual(f.editor.inputText, Self.reviewDraft)
        XCTAssertNotNil(f.editor.polishReview?.warning)
        f.editor.cancelPolish()
        XCTAssertNil(f.editor.polishReview)
    }

    func testPendingReviewCannotSurviveTypingDraftSwitchOrProviderChange() async throws {
        for action in 0..<3 {
            let f = try PolishFixture()
            let review = try await startReview(f)
            switch action {
            case 0: f.editor.inputText += "后来又写的内容"
            case 1: f.editor.createSourceDraft()
            default: f.editor.refreshProviderAccess(canPolish: false, canTranslate: false)
            }
            f.editor.confirmPolishReview(id: review.id)
            XCTAssertNil(f.editor.polishReview)
            XCTAssertFalse(f.editor.isPolishingInput)
            XCTAssertTrue(f.config.configuration.polishVocabulary.isEmpty)
        }
    }

    func testMountedReviewHighlightsAndConfirmsAsOneNativeEdit() async throws {
        let f = try PolishFixture()
        let editor = f.editor
        editor.inputText = Self.reviewDraft
        let host = NSHostingView(rootView: MainPanelView(viewModel: editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 570),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        let source = try XCTUnwrap(sourceEditors(in: host).first)
        window.makeFirstResponder(source)
        var session = try await startReview(f)
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        try writeSnapshot(host, name: "review-before")
        let manager = try XCTUnwrap(source.layoutManager)
        let position = session.rows[0].item.range.location
        XCTAssertNotNil(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: position, effectiveRange: nil))
        session.rows[0].selection = "Resend"
        session.rows[1].selection = "zdraft"
        editor.updatePolishReview(session)
        try await Task.sleep(for: .milliseconds(220))
        host.layoutSubtreeIfNeeded()
        try writeSnapshot(host, name: "review-selected")
        XCTAssertEqual(source.string, Self.reviewDraft)
        editor.confirmPolishReview(id: session.id)
        try await f.waitForRequest(count: 2)
        await f.cloud.finish("用 Resend 发邮件，zdraft 的通知先等等。")
        try await f.waitForCompletion()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(source.string, "用 Resend 发邮件，zdraft 的通知先等等。")
        XCTAssertNil(manager.temporaryAttribute(.underlineStyle, atCharacterIndex: position, effectiveRange: nil))
        XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
        editor.undoAppliedPolish()
        XCTAssertEqual(source.string, Self.reviewDraft)
    }
}
