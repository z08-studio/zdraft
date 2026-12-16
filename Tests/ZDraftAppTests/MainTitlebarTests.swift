import AppKit
import ZDraftCore
import SwiftUI
import XCTest
@testable import ZDraft

@MainActor
final class MainTitlebarTests: XCTestCase {
    func testBrandSpellingAcrossBuilds() {
        XCTAssertEqual(ApplicationEnvironment.productName, "zDraft")
        XCTAssertEqual(ApplicationEnvironment.productDisplayName(isDevelopment: false), "zDraft")
        XCTAssertEqual(ApplicationEnvironment.productDisplayName(isDevelopment: true), "zDraft Dev")
        XCTAssertEqual(MainPanelTitleView.windowTitle, ApplicationEnvironment.current.displayName)
    }

    func testNativeToolbarPreservesContentSizeAndCentersBothAccessories() throws {
        let fixture = try MainTitlebarFixture()
        defer { fixture.cleanUp() }
        fixture.layout()

        let contentView = try XCTUnwrap(fixture.window.contentView)
        XCTAssertEqual(contentView.bounds.width, fixture.expectedContentSize.width, accuracy: 0.5)
        XCTAssertEqual(contentView.bounds.height, fixture.expectedContentSize.height, accuracy: 0.5)
        XCTAssertFalse(fixture.window.isVisible)
        try assertCenteredAndUnclipped(fixture.window)
    }

    func testClickBetweenPinAndSettingsInvokesWindowReset() throws {
        var resetCount = 0
        let fixture = try MainTitlebarFixture { resetCount += 1 }
        defer { fixture.cleanUp() }
        try fixture.clickControl(offsetFromCenter: 0)
        XCTAssertEqual(resetCount, 1)
    }

    func testReadyUpdateFitsWithoutTakingFocusAndLaterRestoresTheTitlebar() throws {
        let updates = ApplicationUpdater()
        let fixture = try MainTitlebarFixture(updates: updates)
        defer { fixture.cleanUp() }
        let window = fixture.window
        window.setContentSize(window.contentMinSize)
        let original = window.titlebarAccessoryViewControllers
        let title = try XCTUnwrap(original.first { $0.layoutAttribute == .left }?.view as? NSHostingView<MainPanelTitleView>)
        title.rootView = MainPanelTitleView(isDevelopment: false)
        updates.prepare(version: "0.8.1") { XCTFail("Later must not trigger an immediate restart") }
        fixture.layout()
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, original.count + 1)
        let reminder = try XCTUnwrap(window.titlebarAccessoryViewControllers.first { !original.contains($0) }).view
        let frame = reminder.convert(reminder.bounds, to: nil)
        XCTAssertGreaterThan(frame.width, 0)
        XCTAssertLessThanOrEqual(reminder.fittingSize.width, frame.width + 0.5)
        XCTAssertLessThanOrEqual(reminder.fittingSize.height, frame.height)
        for accessory in original {
            XCTAssertFalse(frame.intersects(accessory.view.convert(accessory.view.bounds, to: nil)))
        }
        try writeTitlebarSnapshot(window, named: "main-titlebar-update.png")
        updates.deferRestart()
        fixture.layout()
        XCTAssertEqual(window.titlebarAccessoryViewControllers, original)
        try assertCenteredAndUnclipped(window)
    }

    func testPinTogglesTheNativeWindowLevelAndYieldsToAppWindowsAndFullScreen() throws {
        let fixture = try MainTitlebarFixture()
        defer { fixture.cleanUp() }
        let window = fixture.window
        let configURL = fixture.directory.appending(path: "config.json")
        let center = NotificationCenter.default
        XCTAssertEqual(window.level, .normal)
        try fixture.clickControl(offsetFromCenter: -26)
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(ConfigStore(fileURL: configURL).configuration.mainWindowFloatsAboveOthers)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))

        let restored = MainWindowController(rootView: EmptyView(), titlebarAccessoryView: EmptyView(),
                                            configStore: ConfigStore(fileURL: configURL))
        center.post(name: NSWindow.didBecomeKeyNotification, object: restored.window)
        XCTAssertEqual(restored.window.level, .floating)
        restored.window.close()

        let settings = NSWindow()
        center.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        XCTAssertEqual(window.level, .normal)
        center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertEqual(window.level, .floating)
        window.delegate?.windowWillEnterFullScreen?(.init(name: NSWindow.willEnterFullScreenNotification, object: window))
        XCTAssertEqual(window.level, .normal)
        window.delegate?.windowDidFailToEnterFullScreen?(window)
        XCTAssertEqual(window.level, .floating)

        try fixture.clickControl(offsetFromCenter: -26)
        XCTAssertEqual(window.level, .normal)
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertFalse(ConfigStore(fileURL: configURL).configuration.mainWindowFloatsAboveOthers)
    }

    func testDevelopmentAndProductionTitlesFitAfterWindowResizingInBothAppearances() throws {
        let appearance = ZDraftAppearance.shared
        let originalMode = appearance.mode
        defer { appearance.apply(mode: originalMode) }

        let fixture = try MainTitlebarFixture()
        defer { fixture.cleanUp() }
        let titleController = try XCTUnwrap(
            fixture.window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .left }
        )
        let titleHost = try XCTUnwrap(titleController.view as? NSHostingView<MainPanelTitleView>)
        let sizes = [
            ("minimum", NSSize(width: PanelPresentation.minimumContentWidth, height: PanelPresentation.minimumContentHeight)),
            ("wide", NSSize(width: 1_080, height: 560)),
        ]

        for mode: AppAppearanceMode in [.light, .dark] {
            appearance.apply(mode: mode)
            for isDevelopment in [false, true] {
                titleHost.rootView = MainPanelTitleView(isDevelopment: isDevelopment)
                for (sizeName, size) in sizes {
                    fixture.window.setContentSize(size)
                    fixture.layout()

                    let contentView = try XCTUnwrap(fixture.window.contentView)
                    XCTAssertEqual(contentView.bounds.width, size.width, accuracy: 0.5)
                    XCTAssertEqual(contentView.bounds.height, size.height, accuracy: 0.5)
                    try assertCenteredAndUnclipped(fixture.window)
                    try writeTitlebarSnapshot(
                        fixture.window,
                        named: "main-titlebar-\(isDevelopment ? "dev" : "production")-\(mode.rawValue)-\(sizeName).png"
                    )
                }
            }
        }
    }

    private func assertCenteredAndUnclipped(
        _ window: NSWindow,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton), file: file, line: line)
        let closeFrame = closeButton.convert(closeButton.bounds, to: nil)
        let titlebarBottom = window.contentLayoutRect.maxY
        let titlebarTop = window.frame.height
        let titlebarCenter = (titlebarBottom + titlebarTop) / 2
        XCTAssertEqual(closeFrame.midY, titlebarCenter, accuracy: 1, file: file, line: line)

        let accessories = window.titlebarAccessoryViewControllers
        XCTAssertEqual(accessories.count, 2, file: file, line: line)
        for accessory in accessories {
            let view = accessory.view
            let frame = view.convert(view.bounds, to: nil)
            XCTAssertEqual(frame.midY, closeFrame.midY, accuracy: 1, file: file, line: line)
            XCTAssertEqual(frame.minY, titlebarBottom, accuracy: 1, file: file, line: line)
            XCTAssertEqual(frame.maxY, titlebarTop, accuracy: 1, file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.minX, 0, file: file, line: line)
            XCTAssertLessThanOrEqual(frame.maxX, window.frame.width, file: file, line: line)
            XCTAssertLessThanOrEqual(view.fittingSize.width, view.bounds.width + 0.5, file: file, line: line)
            // Check the visible content also has breathing room inside the native titlebar.
            XCTAssertLessThanOrEqual(view.fittingSize.height + 4, view.bounds.height, file: file, line: line)
        }

        let left = try XCTUnwrap(accessories.first { $0.layoutAttribute == .left }, file: file, line: line).view
        let right = try XCTUnwrap(accessories.first { $0.layoutAttribute == .right }, file: file, line: line).view
        let leftFrame = left.convert(left.bounds, to: nil)
        let rightFrame = right.convert(right.bounds, to: nil)
        let rightmostWindowButton = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
            .map { $0.convert($0.bounds, to: nil).maxX }
            .max() ?? closeFrame.maxX
        XCTAssertGreaterThan(leftFrame.minX, rightmostWindowButton, file: file, line: line)
        XCTAssertLessThan(leftFrame.maxX, rightFrame.minX, file: file, line: line)
    }

    private func writeTitlebarSnapshot(_ window: NSWindow, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] else { return }
        let frameView = try XCTUnwrap(window.contentView?.superview)
        // Include the workspace's upper edge to show the titlebar's actual visual center.
        let height = window.frame.height - window.contentLayoutRect.maxY + 36
        let rect = NSRect(
            x: frameView.bounds.minX,
            y: frameView.isFlipped ? frameView.bounds.minY : frameView.bounds.maxY - height,
            width: frameView.bounds.width,
            height: height
        )
        let bitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: rect))
        frameView.cacheDisplay(in: rect, to: bitmap)
        let directoryURL = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directoryURL.appending(path: name))
    }
}

@MainActor
private final class MainTitlebarFixture {
    let directory: URL
    let controller: MainWindowController
    let window: MainWindow
    let expectedContentSize: NSSize

    init(updates: ApplicationUpdater? = nil, resetMainWindow: @escaping () -> Void = {}) throws {
        let application = NSApplication.shared
        let existingWindows = Set(application.windows)
        directory = FileManager.default.temporaryDirectory.appending(path: "main-titlebar-tests-\(UUID())")
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let availableArea = NSScreen.main?.visibleFrame.mapToAvailableContentArea
        let expected = PanelPresentation.contentSize(
            preference: config.configuration.panelSizePreference,
            availableWidth: availableArea?.width,
            availableHeight: availableArea?.height
        )
        expectedContentSize = NSSize(width: expected.width, height: expected.height)
        controller = MainWindowController(
            rootView: MainTitlebarSnapshotContent(),
            titlebarAccessoryView: MainPanelTitlebarControlsView(
                configStore: config, resetMainWindow: resetMainWindow, openSettings: {}
            ),
            configStore: config,
            updates: updates
        )
        window = try XCTUnwrap(application.windows.compactMap { $0 as? MainWindow }.first {
            !existingWindows.contains($0)
        })
    }

    func layout() {
        // Keep this real native window hidden: no app lifecycle, placement saves, or user drafts.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        window.titlebarAccessoryViewControllers.forEach { $0.view.layoutSubtreeIfNeeded() }
    }

    func clickControl(offsetFromCenter offset: CGFloat) throws {
        // AppKit routes mouse events to an ordered window. Keep the fixture invisible.
        window.alphaValue = 0
        window.orderBack(nil)
        layout()
        let controls = try XCTUnwrap(window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .right }).view
        let point = controls.convert(NSPoint(x: controls.bounds.midX + offset, y: controls.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
            window.sendEvent(click)
        }
    }

    func cleanUp() {
        window.close()
        try? FileManager.default.removeItem(at: directory)
        withExtendedLifetime(controller) {}
    }
}

private extension NSRect {
    var mapToAvailableContentArea: PanelContentSize {
        PanelPresentation.availableContentArea(
            visibleWidth: Int(width.rounded()),
            visibleHeight: Int(height.rounded())
        )
    }
}

private struct MainTitlebarSnapshotContent: View {
    var body: some View {
        ZStack {
            ZDraftTheme.Palette.windowCanvas
            RoundedRectangle(cornerRadius: 14)
                .fill(ZDraftTheme.Palette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: 14).stroke(ZDraftTheme.Palette.border)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
