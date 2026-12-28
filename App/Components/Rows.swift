import SwiftUI

/// Two things at the two ends of a line. The largest text leaves no room for both: then one stands under the other.
struct EndsRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    private let alignment: VerticalAlignment
    private let spacing: CGFloat?
    private let gap: CGFloat?
    private let leading: Leading
    private let trailing: Trailing

    init(
        alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, gap: CGFloat? = nil,
        @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.gap = gap
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                leading
                HStack(alignment: alignment, spacing: spacing) { trailing }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment, spacing: spacing) {
                leading
                Spacer(minLength: gap)
                trailing
            }
        }
    }
}

extension View {
    /// For the label of a small button. A finger needs 44 points: what is seen stays as it is, and the gaps around it answer too.
    func reachable(_ around: Double) -> some View {
        padding(.vertical, around).contentShape(.rect).padding(.vertical, -around)
    }
}

/// Children side by side. The first ones wrap where the width ends, the others are left out instead:
/// they stand beyond the end, where the caller clips them.
struct ChipLine: Layout {
    let always: Int
    var spacing = 18.0
    var lineSpacing = 6.0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let places = place(subviews, proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? places.width, height: places.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (view, point) in zip(subviews, place(subviews, bounds.width).points) {
            let point = point ?? CGPoint(x: bounds.width + spacing, y: 0)
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, _ width: Double) -> (points: [CGPoint?], width: Double, height: Double) {
        var points: [CGPoint?] = [], x = 0.0, y = 0.0, line = 0.0, widest = 0.0
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let fits = x == 0 || x + size.width <= width
            guard index < always || fits && y == 0 else {
                points.append(nil)
                continue
            }
            if !fits {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + line)
    }
}

/// Columns of one width, as many as fit. LazyVGrid would build its cells on the render thread, see `FavoriteRow`.
struct IconGrid: Layout {
    var column = 96.0
    var spacing = 20.0
    var lineSpacing = 24.0

    private func columns(_ width: Double) -> (count: Int, width: Double) {
        let count = max(1, Int((width + spacing) / (column + spacing)))
        return (count, (width - spacing * Double(count - 1)) / Double(count))
    }

    private func heights(_ subviews: Subviews, _ columns: (count: Int, width: Double)) -> [Double] {
        stride(from: 0, to: subviews.count, by: columns.count).map { start in
            subviews[start..<min(start + columns.count, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: columns.width, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 0)).width
        let heights = heights(subviews, columns(width))
        return CGSize(width: width, height: heights.reduce(0, +) + lineSpacing * Double(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let columns = columns(bounds.width), heights = heights(subviews, columns)
        for (index, view) in subviews.enumerated() {
            let line = index / columns.count, place = Double(index % columns.count)
            let x = bounds.minX + place * (columns.width + spacing) + columns.width / 2
            let y = bounds.minY + heights[..<line].reduce(0, +) + lineSpacing * Double(line)
            view.place(at: CGPoint(x: x, y: y), anchor: .top, proposal: ProposedViewSize(width: columns.width, height: nil))
        }
    }
}

/// One child as far along the width as `fraction` says.
struct AlongTrack: Layout {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        guard let view = subviews.first else { return }
        let room = max(0, bounds.width - view.sizeThatFits(.unspecified).width)
        view.place(at: CGPoint(x: bounds.minX + room * fraction, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
}
