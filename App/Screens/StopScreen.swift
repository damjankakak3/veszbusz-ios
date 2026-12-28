import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class StopModel {
    private(set) var stop: TransitStop
    private(set) var board = Loadable<DepartureBoard>.loading
    /// A refresh failed while older departures are still shown.
    private(set) var isStale = false
    private(set) var models: [String: VehicleModel] = [:]
    /// The vehicles have not been asked about yet: their line keeps its place, or the list would jump when they come.
    private(set) var awaitsModels = true
    private(set) var services: [String: [TrainFeature]] = [:]
    private(set) var delays: DelayStats?
    /// Offered when nothing leaves from here.
    private(set) var neighbours: [TransitStop] = []
    /// When the departures on screen arrived.
    private(set) var updatedAt: Date?
    @ObservationIgnored private var modelsAt = Date.distantPast
    @ObservationIgnored private var delaysAt = Date.distantPast
    @ObservationIgnored private var extras: Task<Void, Never>?
    @ObservationIgnored private var isNoted = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retrySeconds = 5

    /// The departures seen last on any page, for the first moment of this one.
    @ObservationIgnored static var known: [String: DepartureBoard] = [:]

    init(_ stop: TransitStop) {
        self.stop = stop
        if let seen = Self.known[stop.id], !seen.isSpent(Date()) { board = .ready(seen) }
    }

    func rename(_ name: String?) { if stop.customName != name { stop.customName = name } }

    func run(_ core: AppCore) async {
        // Asked once: a line without known vehicles must not wait for them again.
        if models.isEmpty, modelsAt == .distantPast {
            models = await core.stops.cachedModels(stop.id)
            awaitsModels = models.isEmpty
        }
        if board.value == nil, let cached = await core.stops.cachedBoard(stop.id) { board = .ready(cached) }
        defer {
            extras?.cancel()
            extras = nil
        }
        while !Task.isCancelled {
            await load(core, force: false)
            let wait = failures > 0 ? retrySeconds * 1_000 : board.value?.refreshAfterMs ?? 30_000
            try? await Task.sleep(for: .milliseconds(max(1_000, wait)))
        }
    }

    func load(_ core: AppCore, force: Bool) async {
        do {
            let fresh = try await core.stops.board(stop.id, force: force)
            if var known = fresh.stop {
                // A timetable-only answer has just the name.
                if !known.hasCoordinates, stop.hasCoordinates {
                    let name = known.name
                    known = stop
                    known.name = name
                }
                known.customName = stop.customName
                stop = known
            }
            // On their own: a slow answer must not hold back the next departures.
            if extras == nil {
                extras = Task {
                    await loadExtras(core, fresh)
                    if !Task.isCancelled { extras = nil }
                }
            }
            StopHeadings.shared.learn(fresh, at: stop.id)
            neighbours = fresh.upcoming(Date()).isEmpty ? await core.stops.neighbours(of: stop) : []
            board = .ready(fresh)
            Self.known[stop.id] = fresh
            isStale = false
            failures = 0
            updatedAt = Date()
            if !isNoted {
                isNoted = true
                // Once the page has slid in: this puts the list under it in a new order.
                Task { [stop] in
                    try? await Task.sleep(for: .milliseconds(700))
                    await core.stops.noteViewed(stop)
                    // One used again and again stays among the recent ones.
                    let recents = (try? await core.database.recents()) ?? []
                    if recents.dropFirst().contains(where: { $0.stop.id == stop.id }) { try? await core.database.addRecent(stop) }
                }
            }
        } catch {
            guard !error.isCancellation else { return }
            // Nothing is on its way now: no line stands empty for it.
            awaitsModels = false
            failures += 1
            retrySeconds = error.retrySeconds(after: failures)
            isStale = board.value != nil
            board.fail(error)
        }
    }

    private func loadExtras(_ core: AppCore, _ board: DepartureBoard) async {
        guard !board.isTimetable else { return }
        async let usual: Void = loadDelays(core)
        if modelsAt.timeIntervalSinceNow < -60 {
            modelsAt = Date()
            if let found = try? await core.stops.vehicleModels(stop.id) {
                let listed = Set(board.arrivals.map(\.tripId))
                models = models.filter { listed.contains($0.key) }.merging(found) { $1 }
            } else if Task.isCancelled {
                // The page was left halfway: ask again when it is back.
                modelsAt = .distantPast
                return
            }
            awaitsModels = false
        }
        await usual
        let departures = board.arrivals.compactMap { arrival -> ExtendedRailRepository.Departure? in
            guard services[arrival.tripId] == nil,
                  let trip = RegionalTrip(tripId: arrival.tripId, routeId: arrival.routeId, routeShortName: arrival.routeShortName)
            else { return nil }
            return .init(
                tripId: arrival.tripId, trip: trip,
                serviceDate: arrival.serviceDate ?? Budapest.serviceDate(arrival.scheduledArrival)
            )
        }
        guard !departures.isEmpty else { return }
        let found = await core.trains.rail.services(for: departures)
        for (id, list) in found { services[id] = RegionalTrip.rowFeatures(list) }
    }

    private func loadDelays(_ core: AppCore) async {
        guard delays == nil, delaysAt.timeIntervalSinceNow < -300 else { return }
        delaysAt = Date()
        delays = await core.stops.delayStats(stop.id)
    }

    func usualDelay(_ arrival: StopArrival) -> Int? {
        guard let delays, UsualDelay.applies(to: arrival) else { return nil }
        return UsualDelay.minutes(delays, routeId: arrival.routeId, scheduled: arrival.scheduledArrival)
    }
}

struct StopScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    @State private var model: StopModel
    /// As it was when the page opened: the title must not hop when the star is tapped.
    @State private var wasFavorite: Bool?

    init(stop: TransitStop) { _model = State(initialValue: StopModel(stop)) }

    var body: some View {
        ZStack {
            switch model.board {
            case .loading: PlaceholderPage(label: "Indulások betöltése")
            case .failed(let message):
                FailureView(title: "Nem érhetők el az indulások", message: message) { await model.load(app.core, force: true) }
            case .ready(let board): list(board.settled(now))
            }
        }
        .titles(model.stop.title, (wasFavorite ?? isFavorite) && !hasTwin ? nil : way)
        .onAppear { if wasFavorite == nil { wasFavorite = isFavorite } }
        .toolbar { toolbar }
        .settles([model.board.stage, model.awaitsModels ? 0 : 1, model.services.count, model.neighbours.count, model.isStale ? 1 : 0, model.board.value?.alerts.count ?? 0])
        .onChange(of: app.favorites, initial: true) { _, all in model.rename(all.first { $0.id == model.stop.id }?.customName) }
        .whileVisible { await model.run(app.core) }
        .sensoryFeedback(.success, trigger: isFavorite) { !$0 && $1 }
    }

    /// Helps to choose between the two sides of a road. The code says little, and would only give way to the direction a moment later.
    private var way: String? { model.stop.whereabouts ?? (model.board.stage == 0 ? " " : model.stop.detail) }

    /// The other side of the road is a favourite too, under the same name.
    private var hasTwin: Bool { app.favorites.contains { $0.id != model.stop.id && $0.title == model.stop.title } }

    private var isFavorite: Bool { app.favorites.contains { $0.id == model.stop.id } }

    private func list(_ board: DepartureBoard) -> some View {
        List {
            if !app.isOnline {
                OfflineRow(loadedAt: board.loadedAt).listRowBackground(Color.clear)
            } else if model.isStale {
                StaleRow()
            }
            if board.isTimetable {
                // The server has its own words for the same.
                Label(board.arrivals.isEmpty ? board.note ?? "Csak menetrend, nem élő adat" : "Csak menetrend, nem élő adat", systemImage: "clock").labelStyle(.note)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !board.alerts.isEmpty { AlertsRow(alerts: board.alerts) }
            let arrivals = board.upcoming(now)
            let live = arrivals.filter(\.hasPrediction)
            let firstDoorOnly = !live.isEmpty && live.allSatisfy(\.firstDoorBoarding)
            if firstDoorOnly {
                Label("Itt csak az első ajtón lehet felszállni", systemImage: "door.left.hand.open").labelStyle(.note)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            let onRequest = arrivals.onRequestLines
            if !onRequest.isEmpty {
                Label("\(onRequest.joined(separator: ", ")): \(Wording.onRequest)", systemImage: "phone").labelStyle(.note)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            // After the last one of the day the list goes on in the morning, which must not look like today.
            let today = Array(arrivals.prefix {
                Budapest.calendar.isDate($0.effectiveArrival, inSameDayAs: now) || $0.effectiveArrival.timeIntervalSince(now) < 4 * 3_600
            })
            let later = Array(arrivals.dropFirst(today.count))
            let isFar = !board.isTimetable && arrivals.first.map { $0.effectiveArrival.timeIntervalSince(now) > 3_600 } ?? false
            if !today.isEmpty {
                departures(today, board, title: isFar ? "Egy órán belül nem indul innen járat" : nil, firstDoorOnly, isLast: later.isEmpty)
            }
            let days = Self.byDay(later, now)
            ForEach(days, id: \.name) { day in departures(day.arrivals, board, title: day.name, firstDoorOnly, isLast: day.name == days.last?.name) }
            if arrivals.isEmpty, board.isSpent(now), !model.isStale {
                ProgressView("Indulások betöltése").frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } else if arrivals.isEmpty, board.isSpent(now) {
                ContentUnavailableView(
                    "Nem érhetők el az indulások", systemImage: "wifi.exclamationmark", description: Text("Amint lehet, magától frissül.")
                )
                .listRowBackground(Color.clear)
            } else if arrivals.isEmpty {
                ContentUnavailableView(
                    "Most nem indul járat", systemImage: "moon.zzz",
                    description: Text(board.isTimetable ? "Ma már nincs több indulás." : "A következő \(board.later == nil ? "egy" : "hat") órában nincs indulás innen.")
                )
                .listRowBackground(Color.clear)
                if !model.neighbours.isEmpty {
                    Section(titled: "Pár lépésre innen") {
                        ForEach(model.neighbours) { stop in
                            NavigationLink(value: Screen.stop(stop)) {
                                StopLabel(stop: stop, distance: stop.distance(fromLat: model.stop.lat, lon: model.stop.lon))
                            }
                        }
                    }
                }
            }
        }
        .compactPage()
        .animation(.default, value: board.arrivals.map(\.tripId))
        .refreshable { await model.load(app.core, force: true) }
    }

    /// Outside Budapest the next one may be days away.
    private static func byDay(_ arrivals: [StopArrival], _ now: Date) -> [(name: String, arrivals: [StopArrival])] {
        var days: [(name: String, arrivals: [StopArrival])] = []
        for arrival in arrivals {
            let day = ScheduledTiming(departure: arrival.effectiveArrival, now: now).otherDay ?? "holnap"
            let name = day.prefix(1).uppercased() + day.dropFirst()
            if let known = days.firstIndex(where: { $0.name == name }) { days[known].arrivals.append(arrival) } else { days.append((name, [arrival])) }
        }
        return days
    }

    private func departures(
        _ arrivals: [StopArrival], _ board: DepartureBoard, title: String?, _ firstDoorOnly: Bool, isLast: Bool
    ) -> some View {
        Section {
            ForEach(arrivals, id: \.self.rowId) { arrival in
                NavigationLink(value: destination(arrival, board)) { row(arrival, firstDoorOnly, board.isTimetable) }
            }
        } header: {
            if let title { Text(title).textCase(nil) }
        } footer: {
            if isLast, let updated = model.updatedAt { Text("Frissítve: \(Budapest.clock(updated))").monospacedDigit() }
        }
    }

    @ViewBuilder
    private func row(_ arrival: StopArrival, _ firstDoorOnly: Bool, _ isTimetable: Bool) -> some View {
        ArrivalRow(
            arrival: arrival, model: model.models[arrival.tripId], awaitsModel: model.awaitsModels && arrival.hasPrediction && !isTimetable,
            usualDelay: model.usualDelay(arrival), services: model.services[arrival.tripId] ?? [],
            showsFirstDoor: !firstDoorOnly, showsSource: !isTimetable
        )
    }

    private func destination(_ arrival: StopArrival, _ board: DepartureBoard) -> Screen {
        if board.isTimetable {
            return .regionalTrip(RegionalTripReference(
                tripId: arrival.tripId, route: arrival.routeShortName, headsign: arrival.headsign,
                boardingSeconds: arrival.departureSeconds, boardingStop: board.stop?.name ?? model.stop.name, boarding: arrival.scheduledArrival
            ))
        }
        return .trip(TripReference(
            tripId: arrival.tripId, route: arrival.routeShortName, color: arrival.routeColor,
            headsign: arrival.headsign, stopId: arrival.stopId ?? model.stop.id, departure: arrival.scheduledArrival
        ))
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.stop.hasCoordinates || model.board.stage == 0 {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Séta a megállóhoz", systemImage: "figure.walk") { model.stop.openInMaps() }.disabled(!model.stop.hasCoordinates)
            }
        }
        // A station abroad belongs to another feed: there would be nothing to show for it on the home page.
        if isFavorite || TransitStop.canBeFavorite(model.stop.id) { ToolbarItem(placement: .topBarTrailing) {
            Button(
                isFavorite ? "Eltávolítás a kedvencekből" : "Kedvencekhez adás",
                systemImage: isFavorite ? "star.fill" : "star"
            ) { Task { await app.toggleFavorite(model.stop) } }
        } }
    }
}
