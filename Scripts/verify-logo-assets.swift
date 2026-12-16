#!/usr/bin/env swift

import AppKit
import Foundation

struct AssetVerificationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw AssetVerificationError(message: message) }
}

enum PerimeterExpectation {
    case transparentPadding
    case opaqueFullBleed
}

guard CommandLine.arguments.count <= 2 else {
    fputs("Usage: swift Scripts/verify-logo-assets.swift [design-directory]\n", stderr)
    exit(64)
}

let designDirectory = CommandLine.arguments.count == 2
    ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    : URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Design", isDirectory: true)

func readAsset(_ filename: String) throws -> Data {
    let url = designDirectory.appendingPathComponent(filename)
    do {
        return try Data(contentsOf: url)
    } catch {
        throw AssetVerificationError(message: "Cannot read \(url.path): \(error.localizedDescription)")
    }
}

func verifySVG(_ filename: String) throws {
    let data = try readAsset(filename)
    let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    try require(document.rootElement()?.localName == "svg", "\(filename): missing SVG root element")
    let identifiers = try document.nodes(forXPath: "//@id").compactMap(\.stringValue)
    try require(
        Set(identifiers).count == identifiers.count,
        "\(filename): duplicate SVG IDs; give reused artwork layers unique identifiers"
    )
    let imageElements = try document.nodes(forXPath: "//*[local-name()='image']")
    let source = String(decoding: data, as: UTF8.self).lowercased()
    try require(
        imageElements.isEmpty && !source.contains("data:image/"),
        "\(filename): contains an embedded image; keep the logo source entirely vector"
    )
    try require(
        NSImage(contentsOf: designDirectory.appendingPathComponent(filename)) != nil,
        "\(filename): AppKit cannot render this SVG"
    )
}

func verifyPixels(
    _ image: CGImage,
    label: String,
    blackOnly: Bool,
    perimeter: PerimeterExpectation
) throws {
    let width = image.width
    let height = image.height
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    try pixels.withUnsafeMutableBytes { buffer in
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                    | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw AssetVerificationError(message: "\(label): cannot create an RGBA validation buffer")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    var visibleCount = 0
    var minX = width
    var minY = height
    var maxX = -1
    var maxY = -1
    for y in 0..<height {
        for x in 0..<width {
            let offset = y * bytesPerRow + x * 4
            let alpha = pixels[offset + 3]
            if x == 0 || y == 0 || x == width - 1 || y == height - 1 {
                switch perimeter {
                case .transparentPadding:
                    try require(alpha <= 1, "\(label): artwork touches the canvas edge at (\(x), \(y)); restore transparent padding")
                case .opaqueFullBleed:
                    try require(alpha >= 254, "\(label): transparent pixel at canvas edge (\(x), \(y)); app-icon background must remain full-bleed")
                }
            }
            if blackOnly && alpha > 0 {
                // RGB is premultiplied by alpha; allow one quantization step at antialiased edges.
                let largestChannel = max(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                try require(
                    largestChannel <= 1,
                    "\(label): non-black color at (\(x), \(y)); template artwork must be black with transparency"
                )
            }
            if alpha >= 16 {
                visibleCount += 1
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
    }
    try require(visibleCount > width * height / 100, "\(label): artwork is empty or too faint")
    try require(
        maxX - minX + 1 >= width / 10 && maxY - minY + 1 >= height / 10,
        "\(label): visible artwork has unexpectedly small bounds"
    )
}

func verifyPNG(
    _ data: Data,
    label: String,
    pixels: Int,
    blackOnly: Bool = false,
    perimeter: PerimeterExpectation = .transparentPadding
) throws {
    let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    try require(data.starts(with: signature), "\(label): expected a PNG payload")
    guard let bitmap = NSBitmapImageRep(data: data), let image = bitmap.cgImage else {
        throw AssetVerificationError(message: "\(label): unable to decode PNG")
    }
    try require(
        bitmap.pixelsWide == pixels && bitmap.pixelsHigh == pixels,
        "\(label): expected \(pixels)×\(pixels), found \(bitmap.pixelsWide)×\(bitmap.pixelsHigh)"
    )
    try verifyPixels(image, label: label, blackOnly: blackOnly, perimeter: perimeter)
}

func verifyMenuBarAtDisplaySizes() throws {
    let filename = "zdraft-menubar-template.svg"
    guard let image = NSImage(contentsOf: designDirectory.appendingPathComponent(filename)) else {
        throw AssetVerificationError(message: "\(filename): cannot load optical source")
    }
    for size in [18, 36] {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw AssetVerificationError(message: "Cannot render menu-bar template at \(size)px")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: size, height: size))
        image.draw(
            in: NSRect(x: 0, y: 0, width: size, height: size),
            from: .zero,
            operation: .copy,
            fraction: 1,
            respectFlipped: false,
            hints: [.interpolation: NSImageInterpolation.high]
        )
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = bitmap.cgImage else {
            throw AssetVerificationError(message: "Cannot inspect menu-bar template at \(size)px")
        }
        try verifyPixels(
            rendered,
            label: "menu-bar template at \(size)px",
            blackOnly: true,
            perimeter: .transparentPadding
        )
    }
}

func bigEndianUInt32(in data: Data, at offset: Int) -> Int {
    data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
}

func verifyICNS() throws {
    let filename = "zdraft.icns"
    let data = try readAsset(filename)
    try require(data.count >= 8 && data.starts(with: Data("icns".utf8)), "\(filename): invalid ICNS header")
    try require(bigEndianUInt32(in: data, at: 4) == data.count, "\(filename): declared file length does not match its bytes")

    let requiredSizes = ["icp4": 16, "icp5": 32, "icp6": 64, "ic07": 128, "ic08": 256, "ic09": 512, "ic10": 1024]
    var seen = Set<String>()
    var offset = 8
    while offset < data.count {
        try require(data.count - offset >= 8, "\(filename): truncated chunk header at byte \(offset)")
        let type = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
        let length = bigEndianUInt32(in: data, at: offset + 4)
        try require(length >= 8 && length <= data.count - offset, "\(filename): invalid length for \(type) chunk at byte \(offset)")
        try require(seen.insert(type).inserted, "\(filename): duplicate \(type) representation")
        if let size = requiredSizes[type] {
            let payload = data.subdata(in: (offset + 8)..<(offset + length))
            try verifyPNG(
                payload,
                label: "\(filename) \(type)",
                pixels: size,
                perimeter: .opaqueFullBleed
            )
        }
        offset += length
    }
    let missing = Set(requiredSizes.keys).subtracting(seen).sorted()
    try require(missing.isEmpty, "\(filename): missing icon representations: \(missing.joined(separator: ", "))")
}

do {
    try verifySVG("zdraft-mark.svg")
    print("verified zdraft brand mark SVG")

    let assets: [(name: String, blackOnly: Bool, perimeter: PerimeterExpectation)] = [
        ("zdraft-icon", false, .opaqueFullBleed),
        ("zdraft-menubar-template", true, .transparentPadding),
    ]
    for asset in assets {
        try verifySVG("\(asset.name).svg")
        let filename = "\(asset.name).png"
        try verifyPNG(
            try readAsset(filename),
            label: filename,
            pixels: 1024,
            blackOnly: asset.blackOnly,
            perimeter: asset.perimeter
        )
        print("verified \(asset.name) SVG and PNG")
    }
    try verifyMenuBarAtDisplaySizes()
    print("verified menu-bar template at 18px and 36px")
    try verifyICNS()
    print("verified zdraft.icns: 16, 32, 64, 128, 256, 512, 1024px")
} catch {
    fputs("logo asset verification failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
