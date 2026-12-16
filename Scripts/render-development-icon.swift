import AppKit
import Foundation

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: render-development-icon.swift <source-image> <output-png>\n", stderr)
    exit(64)
}

let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])

guard let sourceImage = NSImage(contentsOf: sourceURL) else {
    fputs("Unable to read source image at \(sourceURL.path)\n", stderr)
    exit(66)
}

let canvasPixels = 1024
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: canvasPixels,
    pixelsHigh: canvasPixels,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bitmapFormat: [.alphaFirst],
    bytesPerRow: 0,
    bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    fputs("Unable to create development icon bitmap\n", stderr)
    exit(70)
}
bitmap.size = NSSize(width: canvasPixels, height: canvasPixels)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high
context.cgContext.clear(CGRect(x: 0, y: 0, width: canvasPixels, height: canvasPixels))
sourceImage.draw(
    in: NSRect(x: 0, y: 0, width: canvasPixels, height: canvasPixels),
    from: .zero,
    operation: .copy,
    fraction: 1,
    respectFlipped: false,
    hints: [.interpolation: NSImageInterpolation.high]
)

// Keep the compact coral badge inside the platform-mask safe area. At 32 and
// 16 px, the color block carries the environment signal even when text softens.
let badgeRect = NSRect(x: 704, y: 96, width: 224, height: 108)
let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 38, yRadius: 38)
NSColor(srgbRed: 0.94, green: 0.34, blue: 0.32, alpha: 1).setFill()
badgePath.fill()
NSColor.white.withAlphaComponent(0.78).setStroke()
badgePath.lineWidth = 4
badgePath.stroke()

let badgeText = "DEV" as NSString
let paragraphStyle = NSMutableParagraphStyle()
paragraphStyle.alignment = .center
let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 58, weight: .heavy),
    .foregroundColor: NSColor.white,
    .paragraphStyle: paragraphStyle
]
badgeText.draw(in: NSRect(x: badgeRect.minX, y: 113, width: badgeRect.width, height: 72), withAttributes: attributes)
context.flushGraphics()
NSGraphicsContext.restoreGraphicsState()

guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
    fputs("Unable to encode development icon\n", stderr)
    exit(70)
}

try pngData.write(to: outputURL, options: .atomic)
