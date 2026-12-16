import AppKit
import ZDraftCore
import SwiftUI
import XCTest
@testable import ZDraft

@MainActor
final class WindowAppearanceIsolationTests: XCTestCase {
    func testAppearanceChangesPreserveStatusItemAndOverlayBackgrounds() throws {
        let application = NSApplication.shared
        let appearance = ZDraftAppearance.shared
        let originalMode = appearance.mode
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer {
            NSStatusBar.system.removeStatusItem(item)
            appearance.apply(mode: originalMode)
        }
        let statusWindow = try XCTUnwrap(item.button?.window)
        let statusBackground = statusWindow.backgroundColor
        XCTAssertTrue(application.windows.contains(statusWindow))

        let overlay = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        overlay.isReleasedWhenClosed = false
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        defer { overlay.close() }
        XCTAssertTrue(application.windows.contains(overlay))

        for mode in AppAppearanceMode.allCases {
            appearance.apply(mode: mode)
            XCTAssertEqual(
                statusWindow.backgroundColor, statusBackground,
                "Appearance changes must preserve the system menu-bar background"
            )
            XCTAssertEqual(
                overlay.backgroundColor, .clear,
                "Appearance changes must preserve transparent overlays"
            )
        }
    }

    func testMainAndSettingsCanvasesFollowAppearanceChangesWhileHidden() throws {
        let application = NSApplication.shared
        let appearance = ZDraftAppearance.shared
        let originalMode = appearance.mode
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "window-appearance-tests-\(UUID())")
        defer {
            appearance.apply(mode: originalMode)
            try? FileManager.default.removeItem(at: directory)
        }

        let existingWindows = Set(application.windows)
        let main = MainWindowController(
            rootView: EmptyView(),
            titlebarAccessoryView: EmptyView(),
            configStore: ConfigStore(fileURL: directory.appending(path: "config.json"))
        )
        let settings = SettingsWindowController(rootView: EmptyView())
        let windows = application.windows.filter {
            !existingWindows.contains($0) && $0.styleMask.contains(.titled)
        }
        defer { windows.forEach { $0.close() } }
        XCTAssertEqual(windows.count, 2)

        withExtendedLifetime((main, settings)) {
            for mode in AppAppearanceMode.allCases {
                appearance.apply(mode: mode)
                for window in windows {
                    XCTAssertFalse(window.isVisible)
                    window.effectiveAppearance.performAsCurrentDrawingAppearance {
                        XCTAssertEqual(
                            window.backgroundColor.usingColorSpace(.sRGB),
                            ZDraftTheme.Palette.appKitWindowCanvas.usingColorSpace(.sRGB)
                        )
                    }
                }
            }
        }
    }
}
