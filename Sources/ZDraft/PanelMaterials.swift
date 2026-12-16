import SwiftUI

/// Title bars, popovers and editors can live in separate hosting views.
/// Respect the same saved choice and the system overrides in each one.
@MainActor
struct PanelMaterials: DynamicProperty {
    @ObservedObject private var appearance = ZDraftAppearance.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var available: Bool { !reduceTransparency && contrast == .standard }
    var usesGlass: Bool { available && appearance.translucentPanels }
}

private struct WindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct WorkspaceBackdrop: View {
    private var materials = PanelMaterials()

    var body: some View {
        ZStack {
            if materials.usesGlass {
                WindowBlur()
                ZDraftTheme.Palette.workspaceWash
                // Fade the corner tint in below the native title bar, including on wide screens.
                ZDraftTheme.Palette.cornerTint
                    .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.32)))
            } else {
                ZDraftTheme.Palette.windowCanvas
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only swap the background. Changing materials must not remount controls or text views.
private struct GlassControlBackground: View {
    let radius: CGFloat
    private var materials = PanelMaterials()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        if materials.usesGlass {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                Color.clear
                    .glassEffect(.regular, in: shape)
                    .background(ZDraftTheme.Palette.glassTint, in: shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.22)) }
            } else {
                shape.fill(.thinMaterial)
            }
            #else
            shape.fill(.thinMaterial)
            #endif
        } else {
            shape.fill(ZDraftTheme.Palette.surface)
                .overlay { shape.strokeBorder(ZDraftTheme.Palette.border) }
        }
    }
}

struct SecondaryPanelBackground: View {
    private var materials = PanelMaterials()

    var body: some View {
        if materials.usesGlass {
            Rectangle().fill(.thinMaterial).overlay(ZDraftTheme.Palette.surfaceRaised.opacity(0.78))
        } else {
            ZDraftTheme.Palette.surfaceRaised
        }
    }
}

struct ActiveMessageHeaderBackground: View {
    private var materials = PanelMaterials()

    var body: some View {
        if materials.usesGlass {
            ZDraftTheme.Palette.activeHeader
        } else {
            ZDraftTheme.Palette.accentSoft
        }
    }
}

extension View {
    func zDraftGlassControl(radius: CGFloat) -> some View {
        background { GlassControlBackground(radius: radius).allowsHitTesting(false) }
    }

    func zDraftNavigationRow(selected: Bool, hovered: Bool) -> some View {
        background {
            if selected {
                GlassControlBackground(radius: ZDraftTheme.Radius.surface).allowsHitTesting(false)
            } else if hovered {
                RoundedRectangle(cornerRadius: 12).fill(ZDraftTheme.Palette.surface.opacity(0.4))
            }
        }
    }

    func zDraftPaper() -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDraftTheme.Radius.paper, style: .continuous)
        return clipShape(shape)
            .background {
                shape.fill(ZDraftTheme.Palette.surface)
                    .shadow(color: ZDraftTheme.Palette.shadow.opacity(0.09), radius: 8, y: 3)
            }
    }
}
