import SwiftUI
import VeszBuszCore
import WidgetKit

/// A line's number on its own colour, as on the stop signs.
public struct RouteBadge: View {
    public enum Size {
        case small, regular, large

        var font: Font {
            switch self {
            case .small: .caption
            case .regular: .subheadline
            case .large: .title2
            }
        }

        var minWidth: CGFloat { self == .small ? 30 : self == .regular ? 44 : 60 }
    }

    private let name: String
    private let color: String
    private let size: Size
    @ScaledMetric private var unit = 1.0
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var rendering

    public init(_ name: String, color: String?, size: Size = .regular) {
        self.name = name
        self.color = RouteColors.hex(name, api: color)
        self.size = size
    }

    public init(_ badge: RideDisplay.Badge, size: Size = .regular) { self.init(badge.name, color: badge.color, size: size) }

    public var body: some View {
        Text(name.isEmpty ? "–" : name)
            .font(size.font.weight(.bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(isPlain ? .primary : Color(hex: RouteColors.readableText(on: color)))
            .padding(.horizontal, (size == .small ? 5 : 8) * unit)
            .padding(.vertical, (size == .small ? 2 : 4) * unit)
            .frame(minWidth: size.minWidth * unit)
            .background(isPlain ? .clear : Color(hex: color), in: .rect(cornerRadius: (size == .small ? 6 : 9) * unit, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: (size == .small ? 6 : 9) * unit, style: .continuous)
                    .strokeBorder(.primary.opacity(edge), lineWidth: edge > 0.3 ? 1 : 0.5)
            }
            .fixedSize()
            .accessibilityLabel("\(name) járat")
    }

    /// A tinted or clear Home Screen paints everything in one colour: the number would be lost on a filled badge.
    private var isPlain: Bool { rendering != .fullColor }

    /// The black of the night lines needs an outline on a dark background.
    private var edge: Double {
        contrast == .increased || isPlain ? 0.6 : scheme == .dark && RouteTint.luminance(color) < 0.05 ? 0.4 : 0.12
    }
}

/// "7 › 4-6 › M3": the lines of a trip in order.
public struct RouteChain: View {
    @Environment(\.dynamicTypeSize) private var textSize
    private let badges: [RideDisplay.Badge]
    private let done: Int

    public init(_ badges: [RideDisplay.Badge], done: Int = 0) {
        self.badges = badges
        self.done = done
    }

    public var body: some View {
        // Four large badges are wider than the phone.
        let layout = textSize.isAccessibilitySize ? AnyLayout(BadgeFlow(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            ForEach(Array(badges.enumerated()), id: \.offset) { index, badge in
                HStack(spacing: 4) {
                    if index > 0 { Image(systemName: "chevron.compact.right").font(.caption2).foregroundStyle(.tertiary) }
                    RouteBadge(badge, size: .small).opacity(index < done ? 0.45 : 1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badges.map(\.name).joined(separator: ", majd "))
    }
}

/// A clock beside what only the timetable knows. Live data is the usual case and needs no mark.
public struct LiveMark: View {
    private let live: Bool

    public init(live: Bool) { self.live = live }

    public var body: some View {
        if !live {
            Image(systemName: "clock")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Csak menetrend")
        }
    }
}

/// How soon something leaves: in colour with live data, beside a clock without.
public struct LiveTime: View {
    private let date: Date
    private let now: Date
    private let live: Bool
    private let font: Font
    private let tint: Color
    private let showsDay: Bool

    public init(_ date: Date, now: Date, live: Bool, font: Font = .title3, tint: Color = ArrivalStatus.onTime.color, showsDay: Bool = true) {
        self.showsDay = showsDay
        self.date = date
        self.now = now
        self.live = live
        self.font = font
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: 5) {
            LiveMark(live: live)
            if showsDay, let day = ScheduledTiming(departure: date, now: now).otherDay {
                Text(day).font(.caption).foregroundStyle(.secondary)
            }
            MinutesLabel(date, now: now, live: live, font: font).foregroundStyle(live ? tint : .primary)
        }
    }
}

/// "7 perc", or the clock time from an hour on.
public struct MinutesLabel: View {
    private let date: Date
    private let now: Date
    private let live: Bool
    private let font: Font

    public init(_ date: Date, now: Date, live: Bool, font: Font = .title3) {
        self.date = date
        self.now = now
        self.live = live
        self.font = font
    }

    /// Rounded like on the routine pages: the same bus says the same everywhere.
    private var minutes: Int { Wording.minutes(from: now, to: date) }

    public var body: some View {
        Group {
            if minutes >= 60 {
                Text(Budapest.clock(date))
            } else if minutes <= 0 {
                Text(date < now && !live ? "késhet" : "most")
            } else {
                Text("\(minutes)").fontWeight(.bold) + Text(" perc").font(.caption).foregroundStyle(Color(.secondaryLabel))
            }
        }
        .font(font.weight(.semibold))
        .monospacedDigit()
        .contentTransition(.numericText(countsDown: true))
        .animation(.smooth, value: minutes)
        .lineLimit(1)
        .fixedSize()
    }
}
