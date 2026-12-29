import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// "47/49 › M3 › 200E": the rides of one way close together, on a second line only when nothing else helps.
struct WayStrip: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let rides: [[RoutineWay.Lines]]

    var body: some View {
        if textSize.isAccessibilitySize {
            BadgeFlow(spacing: 4) { row(naming: 2) }
        } else {
            // Before breaking the line, fewer of the lines that do equally well are named.
            FirstThatFits {
                HStack(spacing: 4) { row(naming: 4) }
                HStack(spacing: 4) { row(naming: 3) }
                HStack(spacing: 4) { row(naming: 2) }
                BadgeFlow(spacing: 4) { row(naming: 3) }
            }
            .clipped()
        }
    }

    private func row(naming limit: Int) -> some View {
        ForEach(Array(rides.enumerated()), id: \.offset) { index, lines in
            HStack(spacing: 4) {
                if index > 0 { Image(systemName: "chevron.compact.right").font(.caption2).foregroundStyle(.tertiary) }
                HStack(spacing: 2) {
                    ForEach(lines, id: \.self) { RouteBadge($0.label(limit: limit), color: $0.color, size: .small) }
                }
            }
        }
    }
}

/// The first child that is no wider than the place, or the last one. The others stand beyond the end, where the caller clips them.
/// Not ViewThatFits: that builds a ForEach on the render thread during animations, and Swift stops the app there.
private struct FirstThatFits: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let size = choice(subviews, proposal.width).map { subviews[$0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) } ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let chosen = choice(subviews, bounds.width)
        for index in subviews.indices {
            let x = index == chosen ? bounds.minX : bounds.maxX + bounds.width + 100
            subviews[index].place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func choice(_ subviews: Subviews, _ width: CGFloat?) -> Int? {
        subviews.indices.first { subviews[$0].sizeThatFits(.unspecified).width <= width ?? .infinity } ?? subviews.indices.last
    }
}
