import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// One departure: line and direction on the left, how soon on the right.
struct ArrivalRow: View {
    let arrival: StopArrival
    var model: VehicleModel?
    /// The type is on its way: an empty line stands for it.
    var awaitsModel = false
    var usualDelay: Int?
    var services: [TrainFeature] = []
    /// Off where a note above the list says it for the whole stop.
    var showsFirstDoor = true
    /// Off where the whole board is a timetable and says so above.
    var showsSource = true
    @ScaledMetric private var badgeWidth = 56.0
    /// The row was there before its vehicle was known. A list lets no animation from outside into its rows, so the row brings it in itself.
    @State private var hasWaited = false
    @State private var arrived: VehicleModel?
    @Environment(\.now) private var now
    @Environment(\.dynamicTypeSize) private var textSize

    private var vehicle: VehicleModel? { hasWaited ? arrived : model }
    private var live: Bool { arrival.hasPrediction && !arrival.scheduled }
    private var isFar: Bool { arrival.effectiveArrival.timeIntervalSince(now) >= 3_600 }

    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                // Side by side the direction would get a letter per line.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        badge
                        Spacer(minLength: 0)
                        time
                    }
                    place(lines: 3)
                }
            } else {
                HStack(spacing: 12) {
                    badge
                    place(lines: 2)
                    time
                }
            }
        }
        .padding(.vertical, 3)
        .onAppear { hasWaited = awaitsModel }
        .onChange(of: model?.displayName) { withAnimation(.smooth(duration: 0.3)) { arrived = model } }
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        // One width for all, so that the directions line up down the list.
        RouteBadge(arrival.routeShortName, color: arrival.routeColor, size: .regular)
            .frame(minWidth: badgeWidth, alignment: .leading)
    }

    private func place(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(arrival.headsign.headsignEnd).lineLimit(lines)
            if let via = arrival.headsign.headsignVia {
                Text("\(via) érintésével").font(.caption).foregroundStyle(.secondary).lineLimit(lines)
            }
            details
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var time: some View {
        VStack(alignment: .trailing, spacing: 2) {
            LiveTime(
                arrival.effectiveArrival, now: now, live: live, font: .title3,
                tint: DelayText.status(arrival.delayMinutes ?? 0).color, showsDay: false
            )
            // From an hour on the time itself stands above: then the day is worth a word, if it is another one.
            if let note = isFar ? ScheduledTiming(departure: arrival.effectiveArrival, now: now).otherDay : Budapest.clock(arrival.effectiveArrival) {
                Text(note).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            // FUTÁR's stand-in for a missing prediction copies the timetable: the usual delay knows better.
            if live, usualDelay == nil {
                DelayText(minutes: arrival.delayMinutes)
            } else if let usualDelay {
                Text("Ilyenkor kb. \(abs(usualDelay)) percet \(usualDelay > 0 ? "késik" : "siet")").foregroundStyle(.secondary)
            } else if let vehicle, typeStandsForSource {
                Text(vehicle.displayName).fontWeight(.regular).foregroundStyle(.secondary)
            } else if showsSource {
                // The clock next to the time says it aloud.
                DelayText(minutes: nil).accessibilityHidden(true)
            }
            marks
        }
        .font(.caption.weight(.medium))
        // Next to three or four marks the words get a little smaller, not two lines.
        .lineLimit(textSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
        if let vehicle, !typeStandsForSource {
            // "csuklós" comes last and must not be cut off.
            Text(vehicle.displayName).font(.caption).foregroundStyle(.secondary).lineLimit(1).allowsTightening(true).minimumScaleFactor(0.8)
        } else if awaitsModel || model != nil && vehicle == nil {
            Text("Mercedes Citaro").font(.caption).foregroundStyle(.tertiary).redacted(reason: .placeholder).accessibilityHidden(true)
        }
    }

    /// Whether a type will come is not known beforehand here. On a line of its own it would push the rows below away,
    /// and the clock next to the time already says that this is the timetable.
    private var typeStandsForSource: Bool { !live && usualDelay == nil && showsSource }

    private var marks: some View {
        HStack(spacing: 5) {
            if !arrival.scheduled, RouteColors.isNight(arrival.routeShortName) { mark("moon.stars.fill", "Éjszakai járat") }
            if arrival.hasAlerts { mark("exclamationmark.triangle.fill", "Járatinformáció", ArrivalStatus.slightDelay.color) }
            if arrival.onRequest == true { mark("phone.fill", "Lehet, hogy előre kell kérni", ArrivalStatus.slightDelay.color) }
            if arrival.wheelchairAccessible { mark("figure.roll", "Akadálymentes jármű") }
            if arrival.bikesAllowed { mark("bicycle", "Kerékpár szállítható") }
            if vehicle?.airConditioned == true || arrival.airConditioned == true || services.contains(.airConditioning) { mark("snowflake", "Klímás jármű") }
            if vehicle?.electricBus == true { mark("bolt.fill", "Elektromos busz") }
            if showsFirstDoor, arrival.firstDoorBoarding { mark("door.left.hand.open", "Itt csak az első ajtón lehet felszállni") }
            ForEach(services.filter { $0 != .airConditioning && $0 != .bike }, id: \.self) { mark($0.symbol, $0.label) }
        }
    }

    private func mark(_ symbol: String, _ label: String, _ color: Color = .secondary) -> some View {
        Image(systemName: symbol).font(.caption2).foregroundStyle(color).accessibilityLabel(label)
    }
}

/// A departure of a stop the rider knows: line and time, nothing else.
struct ArrivalChip: View {
    let arrival: StopArrival
    var saysDay = true
    @Environment(\.now) private var now

    var body: some View {
        let live = arrival.hasPrediction && !arrival.scheduled
        HStack(spacing: 7) {
            RouteBadge(arrival.routeShortName, color: arrival.routeColor, size: .small)
            LiveTime(arrival.effectiveArrival, now: now, live: live, font: .subheadline, tint: DelayText.status(arrival.delayMinutes ?? 0).color, showsDay: saysDay)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        // Said aloud, where it costs no room.
        .accessibilityValue("\(arrival.headsign.headsignEnd) felé" + (live ? ", \(DelayText.words(arrival.delayMinutes))" : ""))
    }
}

extension TrainFeature {
    var symbol: String {
        switch self {
        case .airConditioning: "snowflake"
        case .diningCar: "fork.knife"
        case .bistro: "cup.and.saucer.fill"
        case .firstClass: "1.circle"
        case .secondClass: "2.circle"
        case .premiumClass: "star.circle"
        case .bike: "bicycle"
        case .bikeReservation: "bicycle.circle"
        case .noBike: "nosign"
        case .wheelchairLift, .wheelchair: "figure.roll"
        case .lowFloor: "arrow.down.to.line"
        case .accessibleWC: "toilet.fill"
        case .powerSocket: "powerplug.fill"
        case .wifi: "wifi"
        case .quietZone: "speaker.slash.fill"
        case .familyCompartment: "figure.and.child.holdinghands"
        case .sleeper, .couchette: "bed.double.fill"
        case .seatReservationRequired, .seatReservation: "ticket.fill"
        case .budapestPass, .countryPass: "creditcard.fill"
        }
    }
}
