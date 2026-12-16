import SwiftUI

/// Clip from the bottom while keeping text laid out at its final width and height.
struct MessageDisclosureBody<Content: View>: View {
    let isExpanded: Bool
    let animation: Animation?
    let onSettled: () -> Void
    let content: () -> Content
    @State private var progress: CGFloat
    @State private var keepsBody: Bool

    init(isExpanded: Bool, animation: Animation?, onSettled: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.isExpanded = isExpanded
        self.animation = animation
        self.onSettled = onSettled
        self.content = content
        _progress = State(initialValue: isExpanded ? 1 : 0)
        _keepsBody = State(initialValue: isExpanded)
    }

    var body: some View {
        let visibleFraction = animation == nil ? (isExpanded ? 1.0 : 0.0) : progress
        MessageRevealLayout(progress: visibleFraction) {
            if isExpanded || (keepsBody && animation != nil) { content() }
        }
        .clipped()
        .allowsHitTesting(isExpanded)
        .accessibilityHidden(!isExpanded)
        .onChange(of: isExpanded) { _, expanded in
            if expanded { keepsBody = true }
            withAnimation(animation) {
                progress = expanded ? 1 : 0
            } completion: {
                guard progress == (expanded ? 1 : 0) else { return }
                if progress == 0 { keepsBody = false }
                onSettled()
            }
        }
    }
}

private struct MessageRevealLayout: Layout {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let body = subviews.first else { return .zero }
        let size = body.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: .init(width: bounds.width, height: nil))
    }
}
