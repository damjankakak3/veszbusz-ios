import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// One stop of any timeline in the app.
struct TimelineStop: Identifiable, Equatable {
    enum Mark { case passed, vehicle, upcoming, destination, end }

    var id: Int
    var name: String
    var mark: Mark
    var time: Date?
    /// Struck through next to a differing live time.
    var scheduled: Date?
    var note: String?
    var noteStatus: ArrivalStatus = .unknown
    /// The position is old: the vehicle is shown greyed out.
    var isStale = false
    /// The vehicle has left this stop and is on its way to the next one.
    var isBehind = false
    /// The vehicle has not reached this stop yet, it is heading here.
    var isAhead = false
    /// Placed by the timetable, not by a signal.
    var isEstimate = false

    var isPassed: Bool { mark == .passed || isBehind }
    var isStrong: Bool { (mark == .vehicle && !isBehind) || mark == .destination }
}

/// A stop on a line's own colour, with the vehicle on it.
struct TimelineRow<Detail: View>: View {
    private let stop: TimelineStop
    private let color: String
    private let symbol: String
    private let isFirst: Bool
    private let isLast: Bool
    private let detail: Detail

    @ScaledMetric private var rail = 28.0
    @ScaledMetric private var center = 13.0
    @Environment(\.isTimelineList) private var isInList
    @Environment(\.dynamicTypeSize) private var textSize

    init(
        stop: TimelineStop, color: String, symbol: String = "bus.fill", isFirst: Bool = false, isLast: Bool = false,
        @ViewBuilder detail: () -> Detail = { EmptyView() }
    ) {
        self.stop = stop
        self.color = color
        self.symbol = symbol
        self.isFirst = isFirst
        self.isLast = isLast
        self.detail = detail()
    }

    var body: some View {
        WholeHeight { row }
            // Behind the whole row, so the line runs on into the next one.
            .background(alignment: .leading) { track.frame(width: rail).accessibilityHidden(true) }
            .accessibilityElement(children: .combine)
            .accessibilityValue(place)
            // The vehicle takes its room along. A list resizes its rows at once, so what is in them must not take longer:
            // the name would be cut in half meanwhile.
            .transaction(value: hasVehicle) { if isInList { $0.animation = nil } }
    }

    private var hasVehicle: Bool { stop.mark == .vehicle }

    private var row: some View {
        // Beside the time a very large name would be broken into syllables.
        let isLarge = textSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.name)
                    .font(stop.isStrong ? .body.weight(.semibold) : .body)
                    .foregroundStyle(stop.isPassed ? .secondary : .primary)
                if let note = stop.note {
                    Text(note).font(.caption.weight(.medium)).foregroundStyle(stop.noteStatus.color)
                }
                detail
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)

            if let time = stop.time {
                VStack(alignment: isLarge ? .leading : .trailing, spacing: 1) {
                    Text(Budapest.clock(time))
                        .font(stop.isStrong ? .body.weight(.semibold) : .body)
                        .foregroundStyle(stop.isPassed ? .secondary : .primary)
                    if let scheduled = stop.scheduled, !stop.isPassed, abs(scheduled.timeIntervalSince(time)) >= 60 {
                        Text(Budapest.clock(scheduled)).font(.caption).strikethrough().foregroundStyle(.tertiary)
                            .accessibilityLabel("menetrend szerint \(Budapest.clock(scheduled))")
                    }
                }
                .monospacedDigit()
                .padding(.top, 2)
            }
        }
        .padding(.top, top)
        // Room for the vehicle between this stop and the next, also while it still stands here: leaving must not move the list.
        .padding(.bottom, isLast ? 10 : hasVehicle && !stop.isAhead ? 30 : 14)
        .padding(.leading, rail + 10)
    }

    private var top: Double { isFirst ? 10 : 0 }

    private var place: String {
        switch stop.mark {
        case .vehicle where stop.isEstimate: stop.isBehind ? "Menetrend szerint innen már elindult" : "Menetrend szerint itt jár"
        case .vehicle where stop.isStale: "A jármű utolsó ismert helye"
        case .vehicle: stop.isBehind ? "A jármű innen indult el a következő megálló felé" : stop.isAhead ? "A jármű ide tart" : "A jármű most itt áll"
        // A note says it already, and on somebody's shared trip it is not the reader who gets off.
        case .destination where stop.note == nil: "Itt szállsz le"
        default: ""
        }
    }

    private var track: some View {
        ZStack(alignment: .top) {
            Canvas { @Sendable [stop, color, isFirst, isLast, top, center] context, size in
                func line(_ from: Double, _ to: Double, _ style: some ShapeStyle) {
                    guard to > from else { return }
                    var path = Path()
                    path.move(to: CGPoint(x: size.width / 2, y: from))
                    path.addLine(to: CGPoint(x: size.width / 2, y: to))
                    context.stroke(path, with: .style(style), style: StrokeStyle(lineWidth: 4, lineCap: .butt))
                }
                let passed = AnyShapeStyle(.tertiary), ahead = AnyShapeStyle(RouteTint(color))
                let middle = top + center
                if !isFirst { line(0, middle, stop.isPassed || stop.mark == .vehicle ? passed : ahead) }
                if !isLast { line(middle, size.height, stop.isPassed ? passed : ahead) }
            }
            if stop.isBehind { dot.frame(height: center * 2).padding(.top, top) }
            // One and the same, so that it drives from the stop to the gap after it.
            marker.frame(height: center * 2).padding(.top, top).frame(maxHeight: .infinity, alignment: stop.isBehind ? .bottom : .top)
        }
    }

    private var dot: some View { Circle().fill(Color(.systemGray3)).frame(width: 9, height: 9) }

    @ViewBuilder
    private var marker: some View {
        let text = Color(hex: RouteColors.readableText(on: color))
        switch stop.mark {
        case .vehicle:
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(stop.isStale ? Color.secondary : text)
                .frame(width: 26, height: 26)
                .background(stop.isStale ? Color(.systemGray4) : Color(hex: color), in: .circle)
        case .destination:
            Image(systemName: "flag.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(text)
                .frame(width: 24, height: 24)
                .background(Color(hex: color), in: .circle)
        case .end:
            Circle().fill(Color(.systemBackground)).stroke(RouteTint(color), lineWidth: 4).frame(width: 14, height: 14)
        case .passed:
            dot
        case .upcoming:
            Circle().fill(Color(.systemBackground)).stroke(RouteTint(color), lineWidth: 3).frame(width: 10, height: 10)
        }
    }
}

/// Rounds its height up to whole points: a list leaves a hairline between rows of a broken height.
private struct WholeHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// Folds away the stops before the one that matters.
struct PassedStopsButton: View {
    let count: Int
    @Binding var isOpen: Bool

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.35)) { isOpen.toggle() } } label: {
            // Only the arrow turns, as on the system's own folding rows.
            HStack {
                Text("\(count) előző megálló").font(.subheadline)
                Spacer()
                FoldArrow(isOpen: isOpen)
            }
            .foregroundStyle(.tint)
            .reachable(12)
        }
        .buttonStyle(StillButtonStyle())
        .accessibilityValue(isOpen ? "Kinyitva" : "Becsukva")
    }
}

private struct FoldArrow: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
            .rotationEffect(.degrees(isOpen ? 90 : 0)).animation(.smooth(duration: 0.35), value: isOpen)
            .accessibilityHidden(true)
    }
}

/// Does not fade under the finger: the arrow answers the tap.
private struct StillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// For outside a list, where the system's own style on iOS 26 and later blinks the icon and drops the text in one frame.
struct SteadyDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.smooth(duration: 0.35)) { configuration.isExpanded.toggle() } } label: {
                HStack {
                    configuration.label
                    Spacer()
                    FoldArrow(isOpen: configuration.isExpanded)
                }
                .reachable(12)
            }
            .buttonStyle(StillButtonStyle())
            .accessibilityValue(configuration.isExpanded ? "Kinyitva" : "Becsukva")
            if configuration.isExpanded { configuration.content.transition(.opacity) }
        }
    }
}

extension View {
    /// For a list with `TimelineRow`s: a minimum row height would leave gaps in the line.
    func timelineList() -> some View { environment(\.defaultMinListRowHeight, 1).environment(\.isTimelineList, true) }
}

extension EnvironmentValues {
    @Entry fileprivate var isTimelineList = false
}

extension OnboardJourney {
    /// The live position is known and recent.
    func hasSignal(now: Date) -> Bool { !scheduleOnly && vehicle.hasFreshPosition(now: now, maxAgeSeconds: 180) }

    /// Without a vehicle there is nothing to put on the line; the feed then names the first stop.
    var isPlaced: Bool { scheduleOnly || vehicle.hasValidLocation || currentStopIndex > 0 }

    /// `boardingAt`: where the rider gets on. There the departure counts, as on the board they came from.
    func timeline(now: Date, boardingAt: Int? = nil) -> [TimelineStop] {
        stops.enumerated().map { index, stop in
            let departs = index == boardingAt
            let isEnd = index == stops.count - 1
            let mark: TimelineStop.Mark = index == currentStopIndex && isPlaced ? .vehicle
                : index < currentStopIndex ? .passed
                : index == destinationStopIndex ? .destination
                : isEnd ? .end : .upcoming
            return TimelineStop(
                id: index, name: stop.stop.name, mark: mark, time: departs ? stop.effectiveDeparture : stop.effectiveArrival,
                scheduled: stop.predictedArrival == nil ? nil : departs ? stop.scheduledDeparture : stop.scheduledArrival,
                isStale: !hasSignal(now: now), isBehind: mark == .vehicle && isUnderway, isEstimate: scheduleOnly
            )
        }
    }
}
