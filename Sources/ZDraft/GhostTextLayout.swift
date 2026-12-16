import AppKit

struct GhostTextLayoutKey: Equatable {
    var text: String
    var font: NSFont
    var color: NSColor
    var size: CGSize
    var firstLineIndent: CGFloat
    var lineHeight: CGFloat
    var baselineOffset: CGFloat = 0
}

/// A separate TextKit layout: preview glyphs never enter the host's text storage or undo stack.
@MainActor
final class GhostTextLayout {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    let container: NSTextContainer
    let visibleText: String
    let glyphRange: NSRange

    init(text: String, font: NSFont, color: NSColor, size: CGSize, firstLineIndent: CGFloat, lineHeight: CGFloat,
         baselineOffset: CGFloat = 0) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = firstLineIndent
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        storage = NSTextStorage(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
            .baselineOffset: baselineOffset
        ])
        container = NSTextContainer(containerSize: size)
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        let laidOut = manager.glyphRange(for: container)
        // Only expose complete, visible lines so preview state never references clipped content.
        var end = laidOut.location
        manager.enumerateLineFragments(forGlyphRange: laidOut) { rect, _, _, range, stop in
            if rect.maxY <= size.height + 0.5 { end = NSMaxRange(range) }
            else { stop.pointee = true }
        }
        glyphRange = NSRange(location: 0, length: end)
        let characters = manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        visibleText = (text as NSString).substring(with: characters)
    }

    /// Preserve original glyph positions while the host catches up with typed text. A boundary
    /// inside a composed character or ligature cannot be drawn safely and must wait for fresh AX.
    func remainingGlyphRange(afterUTF16Offset offset: Int) -> NSRange? {
        let visibleLength = (visibleText as NSString).length
        guard offset >= 0, offset <= visibleLength else { return nil }
        if offset == visibleLength { return NSRange(location: NSMaxRange(glyphRange), length: 0) }
        guard (visibleText as NSString).rangeOfComposedCharacterSequence(at: offset).location == offset else { return nil }
        let characterRange = NSRange(location: offset, length: visibleLength - offset)
        var actualCharacters = NSRange()
        let remaining = manager.glyphRange(forCharacterRange: characterRange, actualCharacterRange: &actualCharacters)
        guard actualCharacters.location == offset else { return nil }
        return NSIntersectionRange(remaining, glyphRange)
    }

    func draw(at origin: CGPoint, glyphs: NSRange? = nil) {
        manager.drawGlyphs(forGlyphRange: glyphs ?? glyphRange, at: origin)
    }
}

@MainActor
enum GhostTextAppearance {
    static func hostAppearance(foreground: NSColor?, background: NSColor?) -> NSAppearance? {
        if let background = background?.usingColorSpace(.sRGB) {
            return NSAppearance(named: luminance(of: background) < 0.45 ? .darkAqua : .aqua)
        }
        if let foreground = foreground?.usingColorSpace(.sRGB) {
            return NSAppearance(named: luminance(of: foreground) > 0.6 ? .darkAqua : .aqua)
        }
        return nil
    }

    static func color(foreground: NSColor?, background: NSColor? = nil) -> NSColor {
        guard let foreground = foreground?.usingColorSpace(.sRGB) else { return .secondaryLabelColor }
        if let background = background?.usingColorSpace(.sRGB) {
            return foreground.blended(withFraction: 0.45, of: background) ?? foreground.withAlphaComponent(0.55)
        }
        return foreground.withAlphaComponent(0.55)
    }

    private static func luminance(of color: NSColor) -> CGFloat {
        color.redComponent * 0.2126 + color.greenComponent * 0.7152 + color.blueComponent * 0.0722
    }
}
