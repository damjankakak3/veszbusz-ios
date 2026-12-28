import SwiftUI

/// Lays its children in rows, wrapping where the width ends.
public struct BadgeFlow: Layout {
    private let spacing: Double

    public init(spacing: Double = 6) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.width ?? .infinity
        let places = place(subviews, width)
        return CGSize(width: proposal.width ?? places.width, height: places.height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (view, point) in zip(subviews, place(subviews, bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, _ width: Double) -> (points: [CGPoint], width: Double, height: Double) {
        var points: [CGPoint] = [], x = 0.0, y = 0.0, row = 0.0, widest = 0.0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + row)
    }
}
