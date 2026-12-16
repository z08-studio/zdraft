import AppKit

/// Shared document geometry for native editing and expanded message previews.
@MainActor
enum MessageEditorLayout {
    static let maximumContentWidth: CGFloat = 1200
    static let horizontalMargin: CGFloat = 20
    static let summaryHeight: CGFloat = 34
    static let maximumPreviewWidth: CGFloat = 672
    static let messageSpacing: CGFloat = 12
    static let bodyVerticalInset: CGFloat = 12
    static let previewParagraphSpacing: CGFloat = 10
    static let textHorizontalInset: CGFloat = 13
    static let translationSectionSpacing: CGFloat = 16
    static let translationTextSpacing: CGFloat = 6
    static let caretBottomClearance: CGFloat = 24
    static var bodyPointSize: CGFloat { 14.5 * ZDraftAppearance.shared.editorScale }
    static var lineSpacing: CGFloat { 4 * ZDraftAppearance.shared.editorScale }
    static var writingLineSpacing: CGFloat { 5 * ZDraftAppearance.shared.editorScale }

    // Use the same resolved font in SwiftUI previews, TextKit, placeholders, and ghost text.
    static var bodyFont: NSFont { font(forWriting: false) }
    private static let fontMetrics = NSLayoutManager()
    static var bodyLineHeight: CGFloat {
        ceil(fontMetrics.defaultLineHeight(for: bodyFont)) + lineSpacing
    }

    static var bodyBottomInset: CGFloat { bodyVerticalInset + bodyLineHeight }
    static var minimumBodyHeight: CGFloat { bodyVerticalInset + bodyLineHeight + bodyBottomInset }

    static func font(forWriting: Bool) -> NSFont {
        let size = forWriting ? 17 * ZDraftAppearance.shared.editorScale : bodyPointSize
        return NSFont.systemFont(ofSize: size)
    }

    static var bodyParagraphStyle: NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = bodyLineHeight
        return paragraph
    }
}
