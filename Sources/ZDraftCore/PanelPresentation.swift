import Foundation

public enum PanelPresentation {
    // Keep geometry constants in core so window sizing, preferences, and tests use one contract.
    public static let minimumWidthPercentage = 50
    public static let maximumWidthPercentage = 100
    public static let minimumHeightPercentage = 40
    public static let maximumHeightPercentage = 100
    public static let defaultWidthPercentage = 60
    public static let defaultHeightPercentage = 60
    public static let fallbackAvailableWidth = 1_440
    public static let fallbackAvailableHeight = 900
    public static let minimumContentWidth = 720
    public static let minimumContentHeight = 360
    public static let windowFrameHeightReserve = 48
    public static let screenMargin = 12
    public static let defaultVerticalCenterFractionFromTop = 0.5

    // These were the fixed defaults in the immediately preceding configuration format.
    fileprivate static let legacyDefaultContentWidth = 960
    fileprivate static let legacyDefaultContentHeight = 560

    public static let defaultSizePreference = PanelSizePreference(
        widthPercentage: defaultWidthPercentage,
        heightPercentage: defaultHeightPercentage
    )

    public static func normalized(_ preference: PanelSizePreference) -> PanelSizePreference {
        if let legacySize = preference.legacyContentSize {
            return PanelSizePreference(
                legacyWidth: max(legacySize.width, minimumContentWidth),
                legacyHeight: max(legacySize.height, minimumContentHeight)
            )
        }

        return PanelSizePreference(
            widthPercentage: min(
                max(preference.widthPercentage, minimumWidthPercentage),
                maximumWidthPercentage
            ),
            heightPercentage: min(
                max(preference.heightPercentage, minimumHeightPercentage),
                maximumHeightPercentage
            )
        )
    }

    /// Converts the preceding point-based format on the display where zDraft starts.
    /// The old untouched 960 × 560 default adopts the current percentage default.
    public static func percentagePreference(
        migrating preference: PanelSizePreference,
        availableWidth: Int? = nil,
        availableHeight: Int? = nil
    ) -> PanelSizePreference {
        let normalizedPreference = normalized(preference)
        guard let legacySize = normalizedPreference.legacyContentSize else {
            return normalizedPreference
        }
        if legacySize == PanelContentSize(
            width: legacyDefaultContentWidth,
            height: legacyDefaultContentHeight
        ) {
            return defaultSizePreference
        }
        return sizePreference(
            contentSize: legacySize,
            availableWidth: availableWidth,
            availableHeight: availableHeight
        )
    }

    public static func contentSize(
        preference: PanelSizePreference,
        availableWidth: Int? = nil,
        availableHeight: Int? = nil
    ) -> PanelContentSize {
        let normalizedPreference = normalized(preference)
        if let legacySize = normalizedPreference.legacyContentSize {
            return clampedContentSize(
                legacySize,
                availableWidth: availableWidth,
                availableHeight: availableHeight
            )
        }

        return PanelContentSize(
            width: width(
                percentage: normalizedPreference.widthPercentage,
                availableWidth: availableWidth
            ),
            height: height(
                percentage: normalizedPreference.heightPercentage,
                availableHeight: availableHeight
            )
        )
    }

    public static func sizePreference(
        contentSize: PanelContentSize,
        availableWidth: Int? = nil,
        availableHeight: Int? = nil
    ) -> PanelSizePreference {
        let clampedSize = clampedContentSize(
            contentSize,
            availableWidth: availableWidth,
            availableHeight: availableHeight
        )
        let usableWidth = usableDimension(availableWidth ?? fallbackAvailableWidth)
        let usableHeight = usableDimension(availableHeight ?? fallbackAvailableHeight)
        return normalized(
            PanelSizePreference(
                widthPercentage: percentage(clampedSize.width, of: usableWidth),
                heightPercentage: percentage(clampedSize.height, of: usableHeight)
            )
        )
    }

    public static func clampedContentSize(
        _ preferredSize: PanelContentSize,
        availableWidth: Int? = nil,
        availableHeight: Int? = nil
    ) -> PanelContentSize {
        PanelContentSize(
            width: clampedDimension(
                preferredSize.width,
                available: availableWidth ?? fallbackAvailableWidth,
                minimum: minimumContentWidth
            ),
            height: clampedDimension(
                preferredSize.height,
                available: availableHeight ?? fallbackAvailableHeight,
                minimum: minimumContentHeight
            )
        )
    }

    public static func width(percentage: Int, availableWidth: Int? = nil) -> Int {
        dimension(
            percentage: percentage,
            available: availableWidth ?? fallbackAvailableWidth,
            minimum: minimumContentWidth
        )
    }

    public static func height(percentage: Int, availableHeight: Int? = nil) -> Int {
        dimension(
            percentage: percentage,
            available: availableHeight ?? fallbackAvailableHeight,
            minimum: minimumContentHeight
        )
    }

    /// Converts a screen's visible frame into the content area used by percentage sizing.
    public static func availableContentArea(
        visibleWidth: Int,
        visibleHeight: Int
    ) -> PanelContentSize {
        PanelContentSize(
            width: visibleWidth,
            height: max(minimumContentHeight, visibleHeight - windowFrameHeightReserve)
        )
    }

    private static func dimension(
        percentage: Int,
        available: Int,
        minimum: Int
    ) -> Int {
        let usable = usableDimension(available)
        let clampedPercentage = min(max(percentage, 1), 100)
        let preferred = Int(
            (Double(usable) * Double(clampedPercentage) / 100).rounded()
        )
        return clampedDimension(
            preferred,
            available: available,
            minimum: minimum
        )
    }

    private static func clampedDimension(
        _ preferred: Int,
        available: Int,
        minimum: Int
    ) -> Int {
        let upperBound = usableDimension(available)
        let lowerBound = min(minimum, upperBound)
        return min(max(preferred, lowerBound), upperBound)
    }

    private static func usableDimension(_ available: Int) -> Int {
        max(1, available - screenMargin * 2)
    }

    private static func percentage(_ dimension: Int, of available: Int) -> Int {
        guard available > 0 else { return 100 }
        return Int((Double(dimension) * 100 / Double(available)).rounded())
    }
}

public struct PanelSizePreference: Codable, Equatable, Sendable {
    public var widthPercentage: Int
    public var heightPercentage: Int
    fileprivate var legacyWidth: Int?
    fileprivate var legacyHeight: Int?

    public init(widthPercentage: Int, heightPercentage: Int) {
        self.widthPercentage = widthPercentage
        self.heightPercentage = heightPercentage
        legacyWidth = nil
        legacyHeight = nil
    }

    fileprivate init(legacyWidth: Int, legacyHeight: Int) {
        widthPercentage = PanelPresentation.defaultWidthPercentage
        heightPercentage = PanelPresentation.defaultHeightPercentage
        self.legacyWidth = legacyWidth
        self.legacyHeight = legacyHeight
    }

    public var hasLegacyPointDimensions: Bool {
        legacyWidth != nil || legacyHeight != nil
    }

    fileprivate var legacyContentSize: PanelContentSize? {
        guard hasLegacyPointDimensions else { return nil }
        return PanelContentSize(
            width: legacyWidth ?? PanelPresentation.legacyDefaultContentWidth,
            height: legacyHeight ?? PanelPresentation.legacyDefaultContentHeight
        )
    }

    private enum CodingKeys: String, CodingKey {
        case widthPercentage
        case heightPercentage
        case width
        case height
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedWidthPercentage = try container.decodeIfPresent(
            Int.self,
            forKey: .widthPercentage
        )
        let decodedHeightPercentage = try container.decodeIfPresent(
            Int.self,
            forKey: .heightPercentage
        )
        if decodedWidthPercentage != nil || decodedHeightPercentage != nil {
            self.init(
                widthPercentage: decodedWidthPercentage
                    ?? PanelPresentation.defaultWidthPercentage,
                heightPercentage: decodedHeightPercentage
                    ?? PanelPresentation.defaultHeightPercentage
            )
            return
        }

        let decodedWidth = try container.decodeIfPresent(Int.self, forKey: .width)
        let decodedHeight = try container.decodeIfPresent(Int.self, forKey: .height)
        if decodedWidth != nil || decodedHeight != nil {
            self.init(
                legacyWidth: decodedWidth ?? PanelPresentation.legacyDefaultContentWidth,
                legacyHeight: decodedHeight ?? PanelPresentation.legacyDefaultContentHeight
            )
            return
        }

        self = PanelPresentation.defaultSizePreference
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let legacySize = legacyContentSize {
            try container.encode(legacySize.width, forKey: .width)
            try container.encode(legacySize.height, forKey: .height)
        } else {
            try container.encode(widthPercentage, forKey: .widthPercentage)
            try container.encode(heightPercentage, forKey: .heightPercentage)
        }
    }
}

public struct PanelContentSize: Equatable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}
