import Foundation
import CoreGraphics

public enum InlinePresentation {
    /// External editors cannot reflow their existing text around our preview.
    public static func hasRoomAfterCursor(suffix: String) -> Bool {
        suffix.isEmpty || suffix.hasPrefix("\n") || suffix.hasPrefix("\r")
    }

    /// AX uses a top-left screen origin. Never substitute a mouse or window-corner location.
    public static func validCaret(_ caret: CGRect, inside field: CGRect) -> Bool {
        [caret.minX, caret.minY, caret.width, caret.height,
         field.minX, field.minY, field.width, field.height].allSatisfy(\.isFinite)
            && caret.height >= 5 && caret.height <= 160
            && caret.width >= 0 && caret.width <= 3
            && field.width > 0 && field.height > 0
            && caret.minX >= field.minX && caret.maxX <= field.maxX
            && caret.minY >= field.minY && caret.maxY <= field.maxY
    }

    public static func appKitFrame(fromAX frame: CGRect, primaryScreenTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryScreenTop - frame.maxY, width: frame.width, height: frame.height)
    }
}
