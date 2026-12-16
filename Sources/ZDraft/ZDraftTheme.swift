import AppKit
import Combine
import ZDraftCore
import SwiftUI

@MainActor
final class ZDraftAppearance: ObservableObject {
    static let shared = ZDraftAppearance()

    @Published private(set) var mode: AppAppearanceMode = .system
    @Published private(set) var translucentPanels = AppConfiguration.default.translucentPanels
    @Published private(set) var editorZoomPercentage = AppConfiguration.defaultEditorZoomPercentage

    var editorScale: CGFloat { CGFloat(editorZoomPercentage) / 100 }

    private let canvasWindows = NSHashTable<NSWindow>.weakObjects()

    private init() {}

    func registerCanvasWindow(_ window: NSWindow) {
        canvasWindows.add(window)
        refreshCanvas(of: window)
    }

    func apply(_ configuration: AppConfiguration) {
        if translucentPanels != configuration.translucentPanels {
            translucentPanels = configuration.translucentPanels
        }
        apply(mode: configuration.appearanceMode, editorZoomPercentage: configuration.editorZoomPercentage)
    }

    func apply(mode: AppAppearanceMode, editorZoomPercentage: Int? = nil) {
        if self.mode != mode { self.mode = mode }
        if let editorZoomPercentage {
            let normalized = AppConfiguration.normalizedEditorZoomPercentage(editorZoomPercentage)
            if self.editorZoomPercentage != normalized { self.editorZoomPercentage = normalized }
        }
        let application = NSApplication.shared

        switch mode {
        case .system:
            application.appearance = nil
        case .light:
            application.appearance = NSAppearance(named: .aqua)
        case .dark:
            application.appearance = NSAppearance(named: .darkAqua)
        }

        // NSApplication.windows also includes the menu-bar status window and transparent overlays.
        // Only explicit app canvases should receive an opaque theme background.
        for window in canvasWindows.allObjects {
            refreshCanvas(of: window)
        }
    }

    private func refreshCanvas(of window: NSWindow) {
        window.backgroundColor = ZDraftTheme.Palette.appKitWindowCanvas
        // AppKit-backed title bars and editors do not automatically reevaluate SwiftUI colors.
        window.contentView?.needsDisplay = true
        window.contentView?.needsLayout = true
    }
}

@MainActor
enum ZDraftTheme {
    enum Palette {
        static let brandMark = Color(nsColor: BlueprintColors.brandMark.dynamic)
        static let windowCanvas = Color(nsColor: BlueprintColors.windowCanvas.dynamic)
        static let surface = Color(nsColor: BlueprintColors.surface.dynamic)
        static let surfaceSubtle = Color(nsColor: BlueprintColors.surfaceSubtle.dynamic)
        static let surfaceRaised = Color(nsColor: BlueprintColors.surfaceRaised.dynamic)
        static let shadow = Color(nsColor: AdaptiveColor(0x243B84, 0x030614).dynamic)
        static let violet = Color(nsColor: AdaptiveColor(0x6C45BF, 0xC7ACFF).dynamic)
        static let glassTint = Color(nsColor: AdaptiveColor(0xFFFFFF, 0x495979).dynamic).opacity(0.59)
        static let workspaceWash = LinearGradient(colors: [
            windowCanvas,
            Color(nsColor: AdaptiveColor(0xD0E8FF, 0x1B3655).dynamic).opacity(0.76),
            Color(nsColor: AdaptiveColor(0xDCD7FF, 0x302754).dynamic).opacity(0.78),
            Color(nsColor: AdaptiveColor(0xFFE3E3, 0x472B49).dynamic).opacity(0.8)
        ], startPoint: .top, endPoint: .bottom)
        static let cornerTint = LinearGradient(colors: [
            .clear, Color(nsColor: AdaptiveColor(0xA5EFE0, 0x145264).dynamic).opacity(0.8)
        ], startPoint: .center, endPoint: .bottomTrailing)
        static let primaryFill = LinearGradient(colors: BlueprintColors.primaryStops.map { Color(nsColor: $0.dynamic) },
                                                startPoint: .topLeading, endPoint: .bottomTrailing)
        static let activeHeader = LinearGradient(colors: BlueprintColors.headerStops.map { Color(nsColor: $0.dynamic) },
                                                 startPoint: .leading, endPoint: .trailing)

        private static let sessionTints = [
            AdaptiveColor(0x188FE1, 0x65C6FF), AdaptiveColor(0xEE6255, 0xFF917C),
            AdaptiveColor(0x0C9B79, 0x4FD2AB), AdaptiveColor(0x8E5BE7, 0xBF98FF),
            AdaptiveColor(0xE0810C, 0xFFBD58), AdaptiveColor(0xDE458E, 0xFF93CB),
            AdaptiveColor(0x5365D8, 0x9DA6FF)
        ].map { Color(nsColor: $0.dynamic) }

        // Stable when a session moves, is renamed or pinned. No draft data needs to change.
        static func sessionTint(_ id: UUID) -> Color {
            sessionTints[Int(id.uuid.0) % sessionTints.count]
        }

        static let textPrimary = Color(nsColor: BlueprintColors.textPrimary.dynamic)
        static let textSecondary = Color(nsColor: BlueprintColors.textSecondary.dynamic)
        static let textTertiary = Color(nsColor: BlueprintColors.textTertiary.dynamic)

        static let border = Color(nsColor: BlueprintColors.border.dynamic)
        static let divider = Color(nsColor: BlueprintColors.divider.dynamic)

        static let accent = Color(nsColor: BlueprintColors.accent.dynamic)
        static let accentHover = Color(nsColor: BlueprintColors.accentHover.dynamic)
        static let accentPressed = Color(nsColor: BlueprintColors.accentPressed.dynamic)
        static let accentSoft = Color(nsColor: BlueprintColors.accentSoft.dynamic)
        static let accentBorder = Color(nsColor: BlueprintColors.accentBorder.dynamic)

        static let toDoText = Color(nsColor: BlueprintColors.toDoText.dynamic)
        static let toDoBackground = Color(nsColor: BlueprintColors.toDoBackground.dynamic)

        static let success = Color(nsColor: BlueprintColors.success.dynamic)
        static let warning = Color(nsColor: BlueprintColors.warning.dynamic)
        static let danger = Color(nsColor: BlueprintColors.danger.dynamic)

        // AppKit-backed controls and window chrome resolve from the same semantic palette.
        static let appKitWindowCanvas = BlueprintColors.windowCanvas.dynamic
        static let appKitSurface = BlueprintColors.surface.dynamic
        static let appKitSurfaceSubtle = BlueprintColors.surfaceSubtle.dynamic
        static let appKitTextPrimary = BlueprintColors.textPrimary.dynamic
        static let appKitTextSecondary = BlueprintColors.textSecondary.dynamic
        static let appKitTranslationText = BlueprintColors.translationText.dynamic
        static let appKitTextTertiary = BlueprintColors.textTertiary.dynamic
        static let appKitBorder = BlueprintColors.border.dynamic
        static let appKitAccent = BlueprintColors.accent.dynamic
        static let appKitDanger = BlueprintColors.danger.dynamic
    }

    @MainActor
    enum Typography {
        static let brandTitle = Font.system(size: 18, weight: .semibold)
        static let pageTitle = Font.system(size: 22, weight: .bold, design: .rounded)
        static let workspaceTitle = Font.system(size: 20, weight: .bold, design: .rounded)
        static let navigationLabel = Font.system(size: 13, weight: .medium)
        static let messagePreview = Font.system(size: 12.5, weight: .regular)
        static let messageControl = Font.system(size: 11.5, weight: .medium)
        static let sectionLabel = Font.system(size: 12, weight: .semibold)
        static var editorBody: Font { Font(MessageEditorLayout.bodyFont) }
        static let control = Font.system(size: 13, weight: .regular)
        static let controlStrong = Font.system(size: 13, weight: .semibold)
        static let buttonLabel = Font.system(size: 12, weight: .medium)
        static let helper = Font.system(size: 11, weight: .regular)
        static let status = Font.system(size: 11, weight: .medium)
        static let chip = Font.system(size: 11, weight: .medium)
        static let metadata = Font.system(size: 11, weight: .regular, design: .monospaced)
    }

    enum Radius {
        static let compact: CGFloat = 4
        static let control: CGFloat = 5
        static let surface: CGFloat = 13
        static let message: CGFloat = 11
        static let paper: CGFloat = 17
    }

    enum Stroke {
        static let regular: CGFloat = 1
        static let focus: CGFloat = 2
    }
}

@MainActor
struct ZDraftBrandMark: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let image = ZDraftBrandArtwork.image {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.template)
                    .interpolation(.high)
                    .foregroundStyle(ZDraftTheme.Palette.brandMark)
            } else {
                Image(systemName: "bird.fill")
                    .resizable()
                    .foregroundStyle(ZDraftTheme.Palette.brandMark)
                    .padding(size * 0.12)
            }
        }
        .aspectRatio(contentMode: .fit)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
private enum ZDraftBrandArtwork {
    static let image: NSImage? = {
        guard let url = Bundle.main.url(
            forResource: "zdraftMenuBarTemplate",
            withExtension: "png"
        ) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()
}

enum BlueprintColors {
    static let brandMark = AdaptiveColor(0x215DB3, 0x95BFFF)
    static let windowCanvas = AdaptiveColor(0xE1EDFF, 0x18223A)
    static let surface = AdaptiveColor(0xFFFFFF, 0x1C2233)
    static let surfaceSubtle = AdaptiveColor(0xF2F5FC, 0x171D2D)
    static let surfaceRaised = AdaptiveColor(0xF7F8FE, 0x252E44)
    static let textPrimary = AdaptiveColor(0x17213B, 0xF3F6FF, highContrastLight: 0x0A1627, highContrastDark: 0xFFFFFF)
    static let textSecondary = AdaptiveColor(0x384565, 0xD4DEF5)
    static let textTertiary = AdaptiveColor(0x596584, 0xA7B5D3, highContrastLight: 0x3F4A5C, highContrastDark: 0xCBD6E8)
    static let border = AdaptiveColor(0xD6DEEF, 0x46516D, highContrastLight: 0x8796AB, highContrastDark: 0x8196B4)
    static let divider = AdaptiveColor(0xE9ECF5, 0x343D54, highContrastLight: 0xABB9CB, highContrastDark: 0x657994)
    static let accent = AdaptiveColor(0x215DB3, 0x95BFFF, highContrastLight: 0x0B397D, highContrastDark: 0xC8DDFF)
    static let accentHover = AdaptiveColor(0x174D99, 0xB1D0FF)
    static let accentPressed = AdaptiveColor(0x113F83, 0x88B4FA)
    static let accentSoft = AdaptiveColor(0xE9F1FF, 0x2B4066)
    static let accentBorder = AdaptiveColor(0xAAC8FF, 0x537FC3)
    static let primaryStops = [AdaptiveColor(0x2869DC, 0x2D6ADC), AdaptiveColor(0x3855D4, 0x4F51CF)]
    static let headerStops = [AdaptiveColor(0xDFEFFF, 0x223D65), AdaptiveColor(0xE9E9FF, 0x36305E),
                              AdaptiveColor(0xF9E8F5, 0x4C3052)]
    static let toDoText = AdaptiveColor(0x204F9B, 0xA9CBFF)
    static let toDoBackground = AdaptiveColor(0xE4EDFF, 0x2A4164)
    static let success = AdaptiveColor(0x247B5A, 0x68D3A0)
    static let warning = AdaptiveColor(0x946000, 0xF1BD63)
    static let danger = AdaptiveColor(0xB83F50, 0xFF8E9A)
    static let translationText = AdaptiveColor(0x345E89, 0xB1D4FC)
}

struct AdaptiveColor: Sendable {
    private let light: UInt32
    private let dark: UInt32
    private let highContrastLight: UInt32?
    private let highContrastDark: UInt32?

    init(_ light: UInt32, _ dark: UInt32, highContrastLight: UInt32? = nil, highContrastDark: UInt32? = nil) {
        self.light = light
        self.dark = dark
        self.highContrastLight = highContrastLight
        self.highContrastDark = highContrastDark
    }

    var dynamic: NSColor {
        NSColor(name: nil) { appearance in
            resolved(for: appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua, .darkAqua,
                .accessibilityHighContrastAqua, .aqua,
            ]))
        }
    }

    func resolved(for appearanceName: NSAppearance.Name?) -> NSColor {
        let hex: UInt32 = switch appearanceName {
        case .accessibilityHighContrastDarkAqua: highContrastDark ?? dark
        case .darkAqua: dark
        case .accessibilityHighContrastAqua: highContrastLight ?? light
        default: light
        }

        return NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

struct ZDraftIconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var feedbackColor: Color?
    var isLabeled = false

    func makeBody(configuration: Configuration) -> Body {
        Body(
            configuration: configuration,
            size: size,
            feedbackColor: feedbackColor,
            isLabeled: isLabeled
        )
    }

    struct Body: View {
        let configuration: Configuration
        let size: CGFloat
        let feedbackColor: Color?
        let isLabeled: Bool

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .padding(.horizontal, isLabeled ? 8 : 0)
                .frame(minWidth: size, minHeight: size, maxHeight: size)
                .fixedSize(horizontal: isLabeled, vertical: false)
                .background(backgroundColor, in: Capsule())
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.36)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
        }

        private var foregroundColor: Color {
            if let feedbackColor { return feedbackColor }
            if configuration.isPressed { return ZDraftTheme.Palette.accentPressed }
            if isHovered { return ZDraftTheme.Palette.accentHover }
            return ZDraftTheme.Palette.textSecondary
        }

        private var backgroundColor: Color {
            guard isEnabled else { return .clear }
            if let feedbackColor { return feedbackColor.opacity(isHovered ? 0.16 : 0.10) }
            if configuration.isPressed { return ZDraftTheme.Palette.accentSoft }
            return isHovered ? ZDraftTheme.Palette.accent.opacity(0.12) : .clear
        }
    }
}

struct ZDraftPrimaryActionButtonStyle: ButtonStyle {
    enum Action { case newSession, newDraft }
    let action: Action

    init(_ action: Action) { self.action = action }

    func makeBody(configuration: Configuration) -> Body {
        Body(configuration: configuration, action: action)
    }

    struct Body: View {
        let configuration: Configuration
        let action: Action

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var isHovered = false

        var body: some View {
            styledLabel
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
        }

        @ViewBuilder private var styledLabel: some View {
            switch action {
            case .newSession:
                configuration.label
                    .font(ZDraftTheme.Typography.sectionLabel)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                    .background {
                        Capsule().fill(ZDraftTheme.Palette.primaryFill)
                            .overlay { Capsule().fill(.black.opacity(configuration.isPressed ? 0.18 : isHovered ? 0.08 : 0)) }
                            .shadow(color: ZDraftTheme.Palette.accent.opacity(0.18), radius: 4, y: 1)
                    }
            case .newDraft:
                let shape = RoundedRectangle(cornerRadius: ZDraftTheme.Radius.message, style: .continuous)
                let emphasized = isHovered || configuration.isPressed || contrast == .increased
                configuration.label
                    .font(ZDraftTheme.Typography.controlStrong)
                    .foregroundStyle(ZDraftTheme.Palette.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(minWidth: 220, minHeight: 36)
                    .background {
                        ActiveMessageHeaderBackground()
                            .opacity(emphasized ? 1 : 0.67)
                            .clipShape(shape)
                            .overlay {
                                shape.strokeBorder(emphasized ? ZDraftTheme.Palette.accent
                                    : ZDraftTheme.Palette.accentBorder.opacity(0.8))
                            }
                    }
            }
        }
    }
}

struct ZDraftGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            configuration.label
                .font(ZDraftTheme.Typography.sectionLabel)
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)

            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .zDraftSurface()
    }
}

extension View {
    func zDraftSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDraftTheme.Radius.surface, style: .continuous)
        return background(ZDraftTheme.Palette.surface)
            .clipShape(shape)
            .overlay { shape.stroke(ZDraftTheme.Palette.border, lineWidth: ZDraftTheme.Stroke.regular) }
    }
}
