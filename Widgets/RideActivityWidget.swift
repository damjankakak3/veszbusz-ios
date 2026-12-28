import ActivityKit
import SwiftUI
import VeszBuszCore
import VeszBuszShared
import WidgetKit

/// The running ride on the lock screen and in the Dynamic Island.
struct RideActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RideActivityAttributes.self) { context in
            RideLockScreenView(ride: context.state, isStale: context.isStale)
                .widgetURL(AppURL.ride)
        } dynamicIsland: { context in
            let ride = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { lead(ride, size: .regular).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) {
                    if let date = ride.countdownDate {
                        Countdown(date: date, isLate: ride.isLate).font(.title3.weight(.semibold)).frame(minWidth: 70, alignment: .trailing).padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ride.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                            RideLine(ride: ride, isStale: context.isStale)
                        }
                        RideProgress(ride: ride)
                        RideButtons(ride: ride)
                    }
                    // Clear of the island's round corners.
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                lead(ride, size: .small)
            } compactTrailing: {
                if #available(iOS 27, *) { RoomyTrailing(ride: ride) } else { CompactTrailing(ride: ride) }
            } minimal: {
                if let stops = ride.stopsRemaining {
                    Text("\(stops)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(RouteTint(ride.badge?.color ?? "#5FD0B0"))
                } else {
                    Image(systemName: "bus.fill").foregroundStyle(Color.brand)
                }
            }
            .widgetURL(AppURL.ride)
            // The island is black, like the night lines.
            .keylineTint(ride.badge.map { RouteTint.color($0.color, .dark) } ?? .brand)
        }
    }

    @ViewBuilder
    private func lead(_ ride: RideDisplay, size: RouteBadge.Size) -> some View {
        if let badge = ride.badge ?? ride.departures.first?.badge {
            RouteBadge(badge, size: size)
        } else {
            Image(systemName: "bus.fill").foregroundStyle(Color.brand)
        }
    }
}

private struct CompactTrailing: View {
    let ride: RideDisplay

    var body: some View {
        if let stops = ride.stopsRemaining {
            Text("\(stops) meg.").font(.caption.weight(.semibold)).monospacedDigit()
        } else if let date = ride.countdownDate {
            Countdown(date: date, isLate: ride.isLate).font(.caption.weight(.semibold)).frame(maxWidth: 44)
        }
    }
}

/// In landscape and beside another activity the island is short of room. The line alone tells the most there,
/// and iOS hides a side that is empty.
@available(iOS 27, *)
private struct RoomyTrailing: View {
    @Environment(\.isDynamicIslandLimitedInWidth) private var isNarrow
    let ride: RideDisplay

    var body: some View { if !isNarrow { CompactTrailing(ride: ride) } }
}

extension RideDisplay {
    var countdownDate: Date? { arrival ?? departures.first?.time }
    /// What `countdownDate` counts to is overdue.
    var isLate: Bool { arrival == nil && departures.first?.isLate == true }

    func line(isStale: Bool) -> String {
        // The app is not there any more, whatever the ride was at.
        if isStale { return "Nincs friss adat" }
        guard let stopsRemaining else { return detail }
        if stale { return "Nincs friss adat" }
        return stopsRemaining == 1 ? "A következő megálló" : nextStop.map { "Következő: \($0)" } ?? (scheduleOnly ? "Csak menetrend" : "")
    }
}

/// What comes next, with a clock where only the timetable knows it.
private struct RideLine: View {
    let ride: RideDisplay
    let isStale: Bool

    var body: some View {
        HStack(spacing: 4) {
            LiveMark(live: !ride.scheduleOnly || ride.stopsRemaining == nil || ride.stale || isStale)
            Text(ride.line(isStale: isStale)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// How far the ride is from boarding to the destination, with the stops left.
private struct RideProgress: View {
    let ride: RideDisplay

    var body: some View {
        if let progress = ride.progress, let stops = ride.stopsRemaining {
            HStack(spacing: 10) {
                // Never quite empty, so it reads as a bar right after boarding too.
                ProgressView(value: max(progress, 0.04)).tint(RouteTint(ride.badge?.color ?? "#5FD0B0"))
                Text("\(stops) megálló").font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }
    }
}

/// Counts down by itself between two updates; the clock time from an hour on.
private struct Countdown: View {
    let date: Date
    var isLate = false

    var body: some View {
        // Read once: a moment later it could be past the end of its own range, which stops the widget.
        let now = Date(), left = date.timeIntervalSince(now)
        Group {
            if isLate {
                Text("késhet")
            } else if left >= 3600 {
                Text(Budapest.clock(date))
            } else if left > 0 {
                Text(timerInterval: now...date, countsDown: true, showsHours: false).multilineTextAlignment(.trailing)
            } else {
                Text("most")
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

private struct RideLockScreenView: View {
    let ride: RideDisplay
    let isStale: Bool

    var body: some View {
        // iOS cuts off what is taller than 160 points.
        VStack(alignment: .leading, spacing: ride.departures.count > 1 ? 7 : 10) {
            HStack(spacing: 12) {
                if let badge = ride.badge { RouteBadge(badge) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(ride.title).font(.headline).lineLimit(1)
                    RideLine(ride: ride, isStale: isStale)
                }
                Spacer(minLength: 4)
                if let arrival = ride.arrival {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Budapest.clock(arrival)).font(.title3.weight(.semibold)).monospacedDigit()
                        Text("érkezés").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            RideProgress(ride: ride)
            ForEach(Array(ride.departures.enumerated()), id: \.offset) { _, departure in
                HStack(spacing: 8) {
                    RouteBadge(departure.badge, size: .small)
                    LiveMark(live: departure.live)
                    Text(Budapest.clock(departure.time)).monospacedDigit()
                    Spacer()
                    Countdown(date: departure.time, isLate: departure.isLate).font(.headline).frame(maxWidth: 70, alignment: .trailing)
                }
                .font(.subheadline)
            }
            RideButtons(ride: ride)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, ride.departures.count > 1 ? 12 : 16)
    }
}

private struct RideButtons: View {
    let ride: RideDisplay

    var body: some View {
        // Three of them do not fit side by side with all their words.
        ViewThatFits(in: .horizontal) {
            row(stop: ride.isRoutine ? "Rutin leállítása" : "Leállítás", isTight: false).fixedSize()
            row(stop: "Leállítás", isTight: false).fixedSize()
            row(stop: "Leállítás", isTight: true)
        }
    }

    private func row(stop: String, isTight: Bool) -> some View {
        HStack(spacing: 8) {
            if let boarding = ride.boarding {
                Button("Felszálltam (\(boarding.route))", intent: BoardedIntent(tripId: boarding.tripId)).tint(.brand)
            } else if ride.canUndoBoarding {
                Button("Nem szálltam fel", intent: NotBoardedIntent())
            }
            if ride.isShared {
                Button(intent: StopSharingIntent()) {
                    if isTight { Image(systemName: "person.2.slash.fill").accessibilityLabel("Megosztás vége") } else { Text("Megosztás vége") }
                }
            }
            Button(stop, intent: StopRideIntent()).tint(.red)
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .buttonBorderShape(.capsule)
    }
}
