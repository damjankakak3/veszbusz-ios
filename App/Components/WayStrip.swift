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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { row(naming: 4) }
                HStack(spacing: 4) { row(naming: 3) }
                HStack(spacing: 4) { row(naming: 2) }
                BadgeFlow(spacing: 4) { row(naming: 3) }
            }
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
