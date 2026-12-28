import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// "Úton": what the rider is on now, or the ways to find it.
struct FindRideScreen: View {
    @Environment(AppModel.self) private var app
    @State private var isDetecting = false
    @State private var round = 0

    var body: some View {
        let inRoutine = app.core.routine.isUnderway
        List {
            if app.isRiding { RunningRideSection() }
            Section {
                Button { isDetecting = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "location.magnifyingglass")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Color.brandFill.gradient, in: .circle)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Melyik járat ez?").font(.title3.weight(.semibold))
                            Text("A telefon helyzete alapján megkeresi.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(inRoutine)
            } header: {
                if app.isRiding { Text(inRoutine ? "Rutin közben nem lehet külön követést indítani" : "Másik járat követése").textCase(nil) }
            }
            Section {
                option("Járatszám megadása", "number", .rideByNumber)
                option("Vonat követése", "train.side.front.car", .trains(query: ""))
                option("Közeli megállók", "location.fill", .nearby)
            }
            .disabled(inRoutine)
            Section { PasteLinkRow() }
        }
        .listSectionSpacing(14)
        .settles([app.isRiding, inRoutine])
        .navigationTitle("Úton")
        .sheet(isPresented: $isDetecting) { DetectSheet().id(round).notices(isOpen: isDetecting) }
        .task(id: app.wantsDetection) {
            // From a cold start this runs before the page is on screen, where iOS 18 drops a sheet.
            guard app.wantsDetection, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            app.wantsDetection = false
            isDetecting = !app.isRiding
            // Asked from outside while the sheet is up: it looks again.
            round += 1
        }
    }

    private func option(_ title: String, _ symbol: String, _ screen: Screen) -> some View {
        NavigationLink(value: screen) {
            TileRow(title: title, symbol: symbol)
        }
    }
}

/// Web links open in the browser: a sideloaded app cannot claim them.
private struct PasteLinkRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: "link")
            VStack(alignment: .leading, spacing: 1) {
                Text("Megosztott link")
                Text("Másold ki, és illeszd be itt.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The system may call this off the main thread.
            PasteButton(payloadType: String.self) { @Sendable [app] texts in
                let link = texts.lazy.compactMap { AppLink(pasted: $0) }.first
                Task { @MainActor in
                    if let link { app.open(link) } else { app.say("Ebben nincs VezBusz-link.", symbol: "exclamationmark.triangle.fill") }
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.capsule)
            .tint(Color.brandFill)
        }
        .padding(.vertical, 2)
    }
}

private struct RunningRideSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    @State private var asksToStop = false

    var body: some View {
        Section {
            if let display = app.rideDisplay(now: now) {
                HStack(spacing: 12) {
                    if let badge = display.badge ?? display.departures.first?.badge { RouteBadge(badge) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(display.title).font(.headline)
                        Text(line(display))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let arrival = display.arrival { Text(Budapest.clock(arrival)).font(.title3.weight(.semibold)).monospacedDigit() }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(spacing: 10) { buttons }
            }
            .listRowSeparator(.hidden)
        } header: {
            Text(app.core.routine.state?.preset.name ?? "Futó követés").textCase(nil)
        }
    }

    private func line(_ display: RideDisplay) -> String {
        guard let stops = display.stopsRemaining else { return display.detail }
        return ["Még \(stops) megálló", display.nextStop.map { "következő: \($0)" }].compactMap(\.self).joined(separator: ", ")
    }

    @ViewBuilder
    private var buttons: some View {
        Button { app.showsRide = true } label: { Text("Megnyitás").lineLimit(1).frame(maxWidth: .infinity) }.mainButton()
        Button { asksToStop = true } label: { Text("Befejezés").lineLimit(1).frame(maxWidth: .infinity) }.sideButton()
            .confirmationDialog(app.core.routine.isActive ? "Leállítod a rutint?" : "Befejezed a követést?", isPresented: $asksToStop, titleVisibility: .visible) {
                Button(app.core.routine.isActive ? "Rutin leállítása" : "Követés befejezése", role: .destructive) { app.stopRide() }
            }
    }
}

/// Watches the phone move for a few seconds and matches it to a vehicle.
private struct DetectSheet: View {
    enum Phase {
        case locating, searching, timetable, denied
        case pick([TrackedVehicle], note: String)
        case pickTimetable([TimetableRideCandidate])
        case failed(String)

        /// What it says while it looks, and nil once there is something to choose or do.
        var progress: (title: String, detail: String)? {
            switch self {
            case .locating: ("Helyzet meghatározása", "Pár másodperc, amíg kiderül a haladási irány.")
            case .searching: ("Közeli járművek keresése", "A telefon helyzete alapján.")
            case .timetable: ("Élő adat nélküli járatok keresése", "A megtett út és a menetrend alapján.")
            default: nil
            }
        }

        var step: Int {
            switch self {
            case .locating: 0
            case .searching: 1
            case .timetable: 2
            case .denied: 3
            case .pick: 4
            case .pickTimetable: 5
            case .failed: 6
            }
        }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.locating
    @State private var attempt = 0
    @State private var starting: String?
    @State private var following: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ZStack {
                switch phase {
                case .locating, .searching, .timetable: if let text = phase.progress { progress(text.title, text.detail) }
                case .pick(let vehicles, let note): pick(vehicles, note)
                case .pickTimetable(let rides): pick(rides)
                case .denied: LocationDeniedView { Button("Járatszám megadása", action: byNumber).sideButton() }
                case .failed(let message): failed(message)
                }
            }
            .settles(phase.step)
            .settles(starting)
            .navigationTitle("Melyik járat ez?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Bezárás", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task(id: attempt) { await detect() }
        // Whoever closes it does not want to be followed any more.
        .onDisappear { following?.cancel() }
        // Back from the system settings with the permission given.
        .onChange(of: app.location.isReady) { _, ready in if ready, case .denied = phase { attempt += 1 } }
    }

    private func progress(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "location.magnifyingglass")
                .font(.system(size: 44))
                .foregroundStyle(Color.brand)
                .symbolEffect(.pulse, options: .repeating)
            Text(title).font(.headline).contentTransition(.opacity)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).contentTransition(.opacity)
        }
        .padding(24)
        .accessibilityElement(children: .combine)
    }

    private func pick(_ vehicles: [TrackedVehicle], _ note: String) -> some View {
        List {
            Section {
                ForEach(vehicles, id: \.tripId) { vehicle in
                    Button { start(vehicle.tripId) { try await app.core.follow(vehicle) } } label: {
                        HStack {
                            VehicleLabel(vehicle: vehicle)
                            if starting == vehicle.tripId { ProgressView() }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(note).textCase(nil)
            }
            again
        }
        .compactPage()
    }

    private func pick(_ rides: [TimetableRideCandidate]) -> some View {
        List {
            Section {
                ForEach(rides, id: \.journey.tripId) { ride in
                    Button { start(ride.journey.tripId) { try await app.core.follow(ride) } } label: {
                        HStack(spacing: 12) {
                            RouteBadge(ride.journey.route.shortName, color: ride.journey.route.color)
                            VStack(alignment: .leading, spacing: 2) {
                                let headsign = ride.journey.vehicle.headsign.headsignEnd
                                Text(headsign.isEmpty ? ride.journey.stops.last?.stop.name ?? "" : headsign).lineLimit(1)
                                if ride.fit.delayMinutes == 0 {
                                    Text(DelayText.words(0)).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    DelayText(minutes: ride.fit.delayMinutes).font(.caption)
                                }
                                if let next = ride.journey.stops[safe: ride.fit.stopIndex + 1] {
                                    Text("Következő: \(next.stop.name)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if starting == ride.journey.tripId { ProgressView() }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Ezekre most nincs élő adat. A helyzetet a menetrend és a telefon adja.").textCase(nil)
            }
            again
        }
        .compactPage()
    }

    private var again: some View {
        Section {
            Button("Keresés újra", systemImage: "arrow.clockwise") { attempt += 1 }
            Button("Járatszám megadása", systemImage: "number", action: byNumber)
        }
    }

    private func failed(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Nem sikerült járművet találni", systemImage: "bus")
        } description: {
            Text(message)
        } actions: {
            Button("Újra") { attempt += 1 }.mainButton()
            Button("Járatszám megadása", action: byNumber).sideButton()
        }
    }

    private func byNumber() {
        dismiss()
        app.tab = .ride
        app.paths[.ride] = [.rideByNumber]
    }

    private func detect() async {
        phase = .locating
        guard await app.location.authorize() else { return phase = .denied }
        let location = app.location
        let trace = await location.trace(seconds: 4)
        guard !Task.isCancelled else { return }
        guard !trace.isEmpty else {
            return phase = .failed("Nem sikerült meghatározni a helyzetet. Metróban és alagútban nincs GPS: ott add meg a járat számát.")
        }
        phase = .searching
        do {
            let ride = try await app.core.finder.ride(trace, heading: location.course) {
                await MainActor.run { phase = .timetable }
                return await location.trace(seconds: 12)
            }
            guard !Task.isCancelled else { return }
            switch ride {
            case .found(let vehicle): start(vehicle.tripId) { try await app.core.follow(vehicle) }
            case .timetable(let ride): start(ride.journey.tripId) { try await app.core.follow(ride) }
            case .pick(let vehicles, let note): phase = .pick(vehicles, note: note)
            case .pickTimetable(let rides): phase = .pickTimetable(rides)
            case .nothing:
                phase = .failed("Nincs a közelben követhető jármű. Metróban és alagútban a GPS nem elég pontos: ott add meg a járat számát.")
            }
        } catch {
            if !error.isCancellation { phase = .failed(error.userMessage) }
        }
    }

    private func start(_ id: String, _ follow: @escaping () async throws -> Bool) {
        guard starting == nil else { return }
        starting = id
        following = Task {
            defer { starting = nil }
            await app.askToNotify()
            guard !Task.isCancelled else { return }
            do {
                let isFollowed = try await follow()
                // From here on it closes by itself, which must not stop the rest.
                following = nil
                dismiss()
                guard isFollowed else { return }
                // The sheet has to be gone before the ride can cover the screen.
                try? await Task.sleep(for: .milliseconds(500))
                app.showsRide = true
            } catch {
                guard !error.isCancellation else { return }
                switch phase {
                case .pick, .pickTimetable: app.fail(error)
                // Found alone and started by itself: there is no list to go back to.
                default: phase = .failed(error.userMessage)
                }
            }
        }
    }
}

extension TrackedVehicle {
    /// Some come without an id of their own.
    var rowId: String { vehicleId.isEmpty ? tripId : vehicleId }

    /// The stop it stands in or heads for.
    /// The terminus stands right above, in the direction.
    var placeText: String? {
        closestStopName.map { !approachesStop ? "Most itt áll: \($0)" : $0 == headsign.headsignEnd ? "Következő: végállomás" : "Következő: \($0)" }
    }
}

/// A vehicle in a list: where from, where to, where it is now.
struct VehicleLabel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let vehicle: TrackedVehicle
    var showsRoute = true

    /// Several trains of one line run to the same terminus: where they come from tells them apart.
    private var direction: String {
        if vehicle.headsign.isEmpty { return "Ismeretlen irány" }
        guard vehicle.isTrain, let origin = vehicle.originStopName, !origin.isEmpty else { return vehicle.headsign.headsignEnd }
        return .way(origin, vehicle.headsign.headsignEnd)
    }

    var body: some View {
        HStack(spacing: 12) {
            if showsRoute { RouteBadge(vehicle.routeShortName, color: vehicle.routeColor) }
            VStack(alignment: .leading, spacing: 2) {
                Text(direction).lineLimit(2)
                if let stop = vehicle.placeText { Text(stop).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let plate = vehicle.licensePlate { Text(plate).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                if let here = app.location.here, vehicle.hasValidLocation {
                    Text(formatMeters(vehicle.distance(fromLat: here.lat, lon: here.lon))).font(.subheadline).monospacedDigit()
                }
                if vehicle.scheduleDeviation != 0 { DelayText(minutes: vehicle.delayMinutes).font(.caption) }
                // Which of two buses in a row is where it says it is.
                if let update = vehicle.lastUpdate {
                    Text(Wording.age(seconds: max(0, Int(now.timeIntervalSince(update))))).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Type the number on the vehicle, then pick yours from the ones running.
struct RideByNumberScreen: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var routes = Loadable<[TransitRoute]>.ready([])
    /// What `routes` answers.
    @State private var answered = ""
    @State private var isActive = false
    @State private var hasOpened = false

    var body: some View {
        let typed = query.trimmingCharacters(in: .whitespaces)
        List {
            switch routes {
            case .loading: ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            case .failed(let message):
                ContentUnavailableView("Nem sikerült keresni", systemImage: "wifi.exclamationmark", description: Text(message)).listRowBackground(Color.clear)
            case .ready(let routes):
                ForEach(routes) { route in
                    NavigationLink(value: Screen.vehicles(route)) { RouteLabel(route: route) }
                }
                if routes.isEmpty {
                    ContentUnavailableView(
                        answered.isEmpty ? "Járat száma" : "Nincs ilyen járat", systemImage: "number",
                        description: Text(answered.isEmpty ? "Írd be a busz, villamos vagy vonat számát, például 7E, S70 vagy IC." : "Lehet, hogy elírás van a számban.")
                    )
                    .listRowBackground(Color.clear)
                }
            }
            if TrainCatalog.isTrainQuery(typed) || (answered.count > 2 && routes.value?.isEmpty == true) {
                // On its own: under the empty page's text the card would have no top.
                Section {
                    NavigationLink(value: Screen.trains(query: typed)) {
                        Label("Vonatok erre: \(typed)", systemImage: "train.side.front.car")
                    }
                }
            }
        }
        .compactPage()
        .settles((routes.value ?? []).map(\.id) + ["\(routes.stage)", answered.isEmpty ? "" : "answered"])
        .navigationTitle("Járatszám")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, isPresented: $isActive, placement: .navigationBarDrawer(displayMode: .always), prompt: "Járatszám (pl. 7E, 4-6, M2)")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.characters)
        // Most of them start with a digit.
        .keyboardType(.numbersAndPunctuation)
        .task(id: "\(typed)|\(app.reconnections)") { await search(typed) }
        .task {
            // Opened together with the page, the field hops into the title's place.
            guard !hasOpened else { return }
            hasOpened = true
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { isActive = true }
        }
    }

    private func search(_ text: String) async {
        guard !text.isEmpty else {
            answered = ""
            return routes = .ready([])
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        // Nothing found for "1" says nothing about "100E", but most answers come before a wheel could turn.
        let wheel = Task {
            try await Task.sleep(for: .milliseconds(400))
            if routes.value?.isEmpty ?? true { routes = .loading }
        }
        defer { wheel.cancel() }
        do {
            let found = try await app.core.vehicles.lines(numbered: text)
            guard !Task.isCancelled else { return }
            answered = text
            routes = .ready(found)
        } catch {
            if !error.isCancellation, !Task.isCancelled { routes = .failed(error.userMessage) }
        }
    }
}

/// Everything running on one line right now.
struct LineVehiclesScreen: View {
    @Environment(AppModel.self) private var app
    let route: TransitRoute
    @State private var vehicles = Loadable<[TrackedVehicle]>.loading
    @State private var starting: String?

    var body: some View {
        ZStack {
            if route.type == .metro {
                ContentUnavailableView(
                    "A metró nem követhető", systemImage: "tram.fill.tunnel", description: Text("A metrószerelvények helyzetéről nincs élő adat.")
                )
            } else {
                switch vehicles {
                case .loading: PlaceholderPage(label: "Járművek betöltése", hasBadge: false)
                case .failed(let message): FailureView(title: "Nem sikerült betölteni a járműveket", message: message) { await load() }
                case .ready(let vehicles) where vehicles.isEmpty:
                    ContentUnavailableView(
                        "Most egy sincs úton", systemImage: route.type.symbol, description: Text("Nézz vissza kicsit később.")
                    )
                case .ready(let vehicles): list(vehicles)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    RouteBadge(route.shortName, color: route.color, size: .small)
                    Text("Válassz járművet").font(.headline)
                }
            }
        }
        .settles((vehicles.value ?? []).map(\.vehicleId) + ["\(vehicles.stage)", starting ?? ""])
        .whileVisible {
            guard route.type != .metro else { return }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func list(_ vehicles: [TrackedVehicle]) -> some View {
        List {
            Section(titled: "\(vehicles.count) jármű úton") {
                ForEach(vehicles, id: \.rowId) { vehicle in
                    Button {
                        starting = vehicle.rowId
                        Task {
                            await app.follow { try await app.core.follow(vehicle) }
                            starting = nil
                        }
                    } label: {
                        HStack {
                            VehicleLabel(vehicle: vehicle, showsRoute: false)
                            if starting == vehicle.rowId { ProgressView() }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(starting != nil)
                }
            }
        }
        .compactPage()
        .refreshable { await load() }
    }

    private func load() async {
        do {
            var found = try await app.core.vehicles.vehicles(routeId: route.id).filter { !$0.tripId.isEmpty }
            if let here = app.location.here {
                found.sort { $0.distance(fromLat: here.lat, lon: here.lon) < $1.distance(fromLat: here.lat, lon: here.lon) }
            }
            vehicles = .ready(found)
        } catch {
            vehicles.fail(error)
        }
    }
}
