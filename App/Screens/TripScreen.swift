import MapKit
import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class TripModel {
    private(set) var journey = Loadable<OnboardJourney>.loading
    private(set) var geometry: RouteGeometry?
    /// The last refresh failed: what is shown was true a while ago.
    private(set) var isStale = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retrySeconds = 5

    func run(_ core: AppCore, _ trip: TripReference) async {
        while !Task.isCancelled {
            await load(core, trip)
            try? await Task.sleep(for: .seconds(failures > 0 ? retrySeconds : 30))
        }
    }

    func load(_ core: AppCore, _ trip: TripReference) async {
        do {
            let fresh = try await core.vehicles.journey(tripId: trip.tripId, previous: journey.value, departure: trip.departure)
            if geometry == nil || fresh.stops.count != journey.value?.stops.count { geometry = RouteGeometry.of(fresh) }
            // Half a minute of the way at once: the marker glides there.
            withAnimation(journey.value == nil ? nil : .smooth(duration: 1.5)) { journey = .ready(fresh) }
            failures = 0
            isStale = false
        } catch {
            guard !error.isCancellation else { return }
            failures += 1
            retrySeconds = error.retrySeconds(after: failures)
            isStale = journey.value != nil
            journey.fail(error)
        }
    }
}

/// One trip with its stops, and the vehicle on the map.
struct TripScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let trip: TripReference
    @State private var model = TripModel()
    @State private var showsPassed = false
    @State private var camera = MapCameraPosition.automatic
    @State private var showsMap = false

    var body: some View {
        ZStack {
            switch model.journey {
            case .loading: PlaceholderTrip(label: "Járat betöltése", color: RouteColors.hex(trip.route, api: trip.color), hasMap: true)
            case .failed(let message):
                FailureView(title: "Nem sikerült betölteni a járatot", message: message) { await model.load(app.core, trip) }
            case .ready(let journey): content(journey)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                TripTitle(badge: RouteBadge(trip.route, color: trip.color, size: .small), headsign: trip.headsign.headsignEnd)
            }
        }
        .settles([model.journey.stage, model.isStale ? 1 : 0])
        .whileVisible { await model.run(app.core, trip) }
    }

    private func content(_ journey: OnboardJourney) -> some View {
        List {
            if model.geometry != nil {
                ListMap(isOpen: $showsMap) {
                    RideMap(
                        journey: journey, geometry: model.geometry, vehicleMeters: model.geometry?.vehicleMeters(journey),
                        showsVehicle: journey.vehicle.hasValidLocation, camera: $camera
                    )
                }
                .onAppear { if let geometry = model.geometry, !camera.positionedByUser { camera = geometry.overview } }
            }
            if !app.isOnline { OfflineRow() } else if model.isStale { StaleRow() }
            TripStatus(journey: journey, stopId: trip.stopId)
            if !journey.alertsAhead.isEmpty { AlertsRow(alerts: journey.alertsAhead) }
            if journey.onRequest == true {
                Label(Wording.onRequest.startingWithCapital, systemImage: "phone").labelStyle(.note).font(.footnote).foregroundStyle(.secondary)
            }
            stops(journey)
        }
        .compactPage()
        .timelineList()
        .bottomBar { if journey.vehicle.hasValidLocation, !journey.scheduleOnly { FollowButton(vehicle: journey.vehicle) } }
        .refreshable { await model.load(app.core, trip) }
    }

    private func stops(_ journey: OnboardJourney) -> some View {
        // The stop one looks from stays visible with everything after it.
        let known = trip.stopId.flatMap { id in journey.stops.firstIndex { $0.stop.id == id } }
        let rows = journey.timeline(now: now, boardingAt: known)
        let mine = known ?? rows.count - 1
        let hidden = max(0, journey.isPlaced ? min(journey.currentStopIndex, mine) : known ?? 0)
        let shown = showsPassed || hidden < 2 ? rows : Array(rows.dropFirst(hidden))
        return Section {
            if hidden >= 2 { PassedStopsButton(count: hidden, isOpen: $showsPassed) }
            ForEach(shown) { row in
                Button { app.push(.stop(journey.stops[row.id].stop)) } label: {
                    TimelineRow(
                        stop: noted(row, journey, isMine: row.id == known),
                        color: RouteColors.hex(trip.route, api: trip.color), symbol: journey.route.type.symbol,
                        isFirst: row.id == shown.first?.id, isLast: row.id == rows.count - 1
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Megnyitja a megálló indulásait")
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
            }
        } header: {
            Text("Megállók").textCase(nil)
        }
    }

    private func noted(_ row: TimelineStop, _ journey: OnboardJourney, isMine: Bool) -> TimelineStop {
        var row = row
        if isMine, row.mark == .upcoming || row.mark == .end { row.note = "Kiválasztott megálló" }
        else if row.mark == .end { row.note = "Végállomás" }
        return row
    }
}

/// A trip in the title bar: its line and where it goes.
struct TripTitle: View {
    let badge: RouteBadge
    let headsign: String

    var body: some View {
        HStack(spacing: 8) {
            badge
            Text(headsign).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Late, early or on time, and where the vehicle is.
struct TripStatus: View {
    @Environment(\.now) private var now
    let journey: OnboardJourney
    /// Where the rider waits: until it gets there, that stop's delay counts, as on the board they came from.
    var stopId: String?

    private var delay: Int? {
        guard !journey.scheduleOnly,
              let stop = journey.upcomingStops.first(where: { $0.stop.id == stopId && $0.predictedArrival != nil })
                ?? journey.currentStop.flatMap({ $0.predictedArrival == nil ? nil : $0 })
                ?? journey.upcomingStops.first(where: { $0.predictedArrival != nil }),
              let predicted = stop.predictedArrival else { return nil }
        if stop.stop.id == stopId { return delayMinutes(seconds: stop.effectiveDeparture.epochSeconds - stop.scheduledDeparture.epochSeconds) }
        return delayMinutes(seconds: predicted.epochSeconds - stop.scheduledArrival.epochSeconds)
    }

    private var position: String {
        guard journey.vehicle.hasValidLocation, let stop = journey.currentStop else { return "Nem látszik, hol jár éppen" }
        if !journey.hasSignal(now: now) {
            return journey.vehicle.lastUpdate.map { "Utolsó jelzés: \(Budapest.clock($0)) · \(stop.stop.name)" } ?? "Nincs friss járműadat"
        }
        if journey.isUnderway, let next = journey.nextStop {
            return "Következő: \(next.stop.name)\u{A0}·\u{A0}\(Budapest.clock(next.effectiveArrival))"
        }
        return "Most itt áll: \(stop.stop.name)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: delay == nil ? "clock" : journey.route.type.symbol)
                .font(.title3).foregroundStyle(DelayText.status(delay).color).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                DelayText(minutes: delay).font(.headline)
                Text(position).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A trip outside Budapest: only the timetable knows it.
struct RegionalTripScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    let trip: RegionalTripReference
    @State private var stops = Loadable<[TransitV2TripStop]>.loading
    @State private var showsPassed = false
    @State private var showsMap = false

    var body: some View {
        ZStack {
            switch stops {
            case .loading: PlaceholderTrip(label: "Járat betöltése", color: RouteColors.regional, hasMap: true)
            case .failed(let message): FailureView(title: "Nem sikerült betölteni a járatot", message: message) { await load() }
            case .ready(let stops) where stops.isEmpty:
                ContentUnavailableView("Nincs megállólista", systemImage: "list.bullet", description: Text("Ehhez a járathoz most nem érhető el."))
            case .ready(let stops): list(stops)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                TripTitle(badge: RouteBadge(trip.route, color: RouteColors.regional, size: .small), headsign: trip.headsign.headsignEnd)
            }
        }
        .settles(stops.stage)
        .task { await load() }
    }

    private func list(_ stops: [TransitV2TripStop]) -> some View {
        // Two stops close to each other may share the minute.
        let boarding = trip.boardingSeconds.flatMap { seconds in
            stops.firstIndex { $0.departureSeconds == seconds && $0.name == trip.boardingStop } ?? stops.firstIndex { $0.departureSeconds == seconds }
        }
        let hidden = boarding ?? 0, folds = hidden >= 2
        let first = folds && !showsPassed ? hidden : 0
        return List {
            map(stops, boarding)
            Label("Csak menetrend", systemImage: "clock").labelStyle(.note).font(.footnote).foregroundStyle(.secondary)
            Section(titled: "Megállók") {
                if folds { PassedStopsButton(count: hidden, isOpen: $showsPassed) }
                ForEach(Array(stops.enumerated()).dropFirst(first), id: \.offset) { index, stop in
                    let isEnd = index == stops.count - 1
                    TimelineRow(
                        stop: TimelineStop(
                            id: index, name: stop.name,
                            mark: index < boarding ?? 0 ? .passed : isEnd ? .end : .upcoming, time: time(stop, boarding.map { stops[$0] }),
                            note: index == boarding ? "Felszállás" : isEnd ? "Végállomás" : nil
                        ),
                        color: RouteColors.regional, isFirst: index == first, isLast: isEnd
                    )
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
                }
            }
        }
        .compactPage()
        .timelineList()
    }

    /// Straight from stop to stop: the timetable has no line for the road.
    @ViewBuilder
    private func map(_ stops: [TransitV2TripStop], _ boarding: Int?) -> some View {
        let placed = stops.enumerated().filter { isValidCoordinate($0.element.lat, $0.element.lon) }
            .map { (index: $0.offset, point: CLLocationCoordinate2D(latitude: $0.element.lat, longitude: $0.element.lon)) }
        let line = RouteTint.color(RouteColors.regional, scheme)
        if placed.count > 1 {
            // Framed by the trip: the rider may be on the other side of the country.
            ListMap(isOpen: $showsMap) {
                Map(initialPosition: .showing(placed.map { GeoPt(lat: $0.point.latitude, lon: $0.point.longitude) })) {
                    MapPolyline(coordinates: placed.map(\.point)).stroke(line, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    ForEach(placed, id: \.index) { index, point in
                        Annotation("", coordinate: point, anchor: .center) {
                            Circle().fill(index == boarding ? line : .white).stroke(line, lineWidth: 2.5)
                                .frame(width: index == boarding ? 15 : 9, height: index == boarding ? 15 : 9)
                        }
                        .annotationTitles(.hidden)
                    }
                    UserAnnotation()
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .mapControlVisibility(.hidden)
            }
            .accessibilityHidden(true)
        }
    }

    /// Seconds count from the service day's start, so they are set against the boarding time.
    private func time(_ stop: TransitV2TripStop, _ boarding: TransitV2TripStop?) -> Date? {
        guard let from = boarding?.departureSeconds ?? trip.boardingSeconds else { return nil }
        return trip.boarding.addingTimeInterval(Double(stop.departureSeconds - from))
    }

    private func load() async {
        do { stops = .ready(try await app.core.backend.regionalTrip(trip.tripId)) } catch { stops.fail(error) }
    }
}
