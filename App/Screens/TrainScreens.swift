import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class TrainListModel {
    private(set) var trains = Loadable<[ActiveTrain]>.loading
    private(set) var rows: [TrainRow] = []
    private(set) var station: StationFilter?
    private(set) var isExtending = false
    /// nil until asked for, then how many more it found.
    private(set) var extendedCount: Int?
    private(set) var canExtend = false
    private(set) var extendFailed = false
    /// The last refresh failed: the trains on screen may be elsewhere by now.
    private(set) var isStale = false
    /// Origins and delays are in, or were not worth waiting for: rows that grow push the others away under the finger.
    private(set) var isSettled = false

    /// On screen now, and those whose details are on their way.
    @ObservationIgnored private var visible: Set<String> = []
    @ObservationIgnored private var wanted: Task<Void, Never>?
    @ObservationIgnored private var extended: [ActiveTrain] = []
    @ObservationIgnored private var info: [String: TrainTripInfo] = [:]
    @ObservationIgnored private var extras: [String: TrainExtras] = [:]
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var place: TrainStation?
    @ObservationIgnored private var group: TrainGroup?
    /// The latest one known: requests under way when it arrives must not put the old order back.
    @ObservationIgnored private var here: GeoPt?

    func run(_ core: AppCore, here: @escaping () -> GeoPt?) async {
        canExtend = await core.trains.extendedSearchAvailable
        while !Task.isCancelled {
            await load(core, here())
            try? await Task.sleep(for: .seconds(30))
        }
    }

    func load(_ core: AppCore, _ here: GeoPt?) async {
        self.here = here ?? self.here
        do {
            trains = .ready(try await core.trains.activeTrains())
            isStale = false
            if extendedCount != nil { extended = await core.trains.extendedTrains() ?? extended }
        } catch {
            guard !error.isCancellation else { return }
            isStale = trains.value != nil
            trains.fail(error)
        }
        // Trains leave the station while the list is open.
        if let place {
            let calls = await core.trains.calls(at: place)
            if !calls.isEmpty, place == self.place { station?.calls = calls }
        }
        publish()
        if !isSettled, trains.value != nil {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                isSettled = true
            }
        }
        await loadDetails(core)
    }

    /// A row came on screen. Further down the list the details load a little before one gets there:
    /// a row that grows in sight pushes the others away.
    func appeared(_ train: ActiveTrain, _ core: AppCore) {
        visible.insert(train.id)
        guard wanted == nil, let at = rows.firstIndex(where: { $0.train.id == train.id }),
              rows[at..<min(at + 6, rows.count)].contains(where: { !$0.train.isSecondary && info[$0.train.id] == nil })
        else { return }
        wanted = Task {
            try? await Task.sleep(for: .milliseconds(200))
            wanted = nil
            await loadDetails(core)
        }
    }

    func disappeared(_ train: ActiveTrain) { visible.remove(train.id) }

    func filter(_ text: String, _ group: TrainGroup?, _ core: AppCore, _ here: GeoPt?) async {
        query = text
        self.group = group
        self.here = here ?? self.here
        publish()
        // A place name also means the trains calling at that station.
        guard let place = TrainCatalog.placeQuery(text, knownShortNames: await core.trains.knownShortNames) else {
            station = nil
            self.place = nil
            return publish()
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let found = await core.trains.station(place)
        guard !Task.isCancelled else { return }
        if let found {
            let calls = await core.trains.calls(at: found)
            guard !Task.isCancelled else { return }
            station = StationFilter(stationName: found.name, tokens: Set(TrainCatalog.searchTokens(place)), calls: calls)
        } else {
            station = nil
        }
        self.place = found
        publish()
        await loadDetails(core)
    }

    func extend(_ core: AppCore) async {
        isExtending = true
        extendFailed = false
        let found = await core.trains.extendedTrains()
        extendFailed = found == nil
        extended = found ?? []
        extendedCount = found?.count
        isExtending = false
        publish()
    }

    private func publish() {
        guard let live = trains.value else { return }
        let numbers = Set(live.compactMap(\.trainNumber))
        let more = extended.filter { train in train.trainNumber.map { !numbers.contains($0) } ?? true }
        rows = TrainListFilter.rows(live + more, query: query, group: group, info: info, station: station, user: here, extras: extras)
    }

    /// Origins, delays and services of the rows on top and of those on screen.
    private func loadDetails(_ core: AppCore) async {
        let last = rows.lastIndex { visible.contains($0.train.id) } ?? 0
        let top = rows.enumerated().filter { $0 < 12 || visible.contains($1.train.id) || (last...last + 12).contains($0) }.map(\.element.train)
        await withTaskGroup(of: (String, TrainTripInfo?).self) { group in
            for train in top { group.addTask { (train.id, await core.trains.info(train)) } }
            var missing = Set(top.prefix(8).map(\.id))
            for await (id, found) in group {
                if let found { info[id] = found }
                // Those one sees first are in: the list may come, the rest arrives below the edge.
                missing.remove(id)
                if missing.isEmpty, !isSettled {
                    publish()
                    isSettled = true
                }
            }
        }
        guard !Task.isCancelled else { return }
        // The rows grow: under the eye they do it slowly.
        withAnimation(isSettled ? .smooth(duration: 0.3) : nil) { publish() }
        isSettled = true
        let services = await core.trains.extras(top)
        for train in top { if let number = train.trainNumber, let found = services[number] { extras[number] = found } }
        withAnimation(.smooth(duration: 0.3)) { publish() }
    }
}

/// Every MÁV train running now, the nearest first.
struct TrainListScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model = TrainListModel()
    @State private var query: String
    @State private var group: TrainGroup?

    init(query: String) { _query = State(initialValue: query) }

    var body: some View {
        ZStack {
            switch model.trains {
            case .loading: PlaceholderPage(label: "Vonatok keresése")
            case .failed(let message):
                FailureView(title: "Nem sikerült betölteni a vonatokat", message: message) { await model.load(app.core, app.location.here) }
            case .ready where !model.isSettled: PlaceholderPage(label: "Vonatok keresése")
            case .ready(let trains): list(total: trains.count)
            }
        }
        .navigationTitle("Vonatok")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Állomás, célállomás vagy vonatnem")
        .autocorrectionDisabled()
        .settles([model.trains.stage, model.isSettled ? 1 : 0])
        .task { _ = await app.location.current(maxAge: 60) }
        .whileVisible { await model.run(app.core) { app.location.here } }
        .task(id: "\(query)|\(group?.rawValue ?? -1)|\(app.location.here != nil)") { await model.filter(query, group, app.core, app.location.here) }
    }

    private func list(total: Int) -> some View {
        List {
            if model.isStale { StaleRow() }
            Section {
                Picker("Vonatok", selection: $group) {
                    Text("Mind").tag(TrainGroup?.none)
                    ForEach(TrainGroup.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            .listSectionSpacing(8)
            let sections = sections
            ForEach(sections, id: \.title) { section in
                Section {
                    ForEach(section.rows) { row in
                        NavigationLink(value: Screen.train(row.train)) { TrainRowLabel(row: row) }
                            .onAppear { model.appeared(row.train, app.core) }
                            .onDisappear { model.disappeared(row.train) }
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(section.title)
                        Spacer(minLength: 8)
                        if section.title == sections.first?.title {
                            Text(summary(total)).font(.footnote).fontWeight(.regular).foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .textCase(nil)
                }
            }
            if model.rows.isEmpty {
                ContentUnavailableView(
                    total == 0 ? "Most nem fut vonat" : "Nincs ilyen vonat", systemImage: "train.side.front.car",
                    description: Text("Írj be egy állomást vagy célállomást, például Szeged vagy Cegléd.")
                )
                .listRowBackground(Color.clear)
            }
            if model.canExtend, model.extendedCount == nil {
                Section {
                    Button { Task { await model.extend(app.core) } } label: {
                        HStack {
                            Label(model.extendFailed ? "Bővebb keresés újra" : "Bővebb keresés", systemImage: "globe.europe.africa.fill")
                            if model.isExtending { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(model.isExtending)
                } footer: {
                    Text(model.extendFailed
                        ? "A bővebb keresés most nem érhető el."
                        : "Azokat a vonatokat is keresi, amelyekről a BKK nem ad élő adatot.")
                }
            } else if model.extendedCount == 0 {
                Section {} footer: { Text("A bővebb keresés nem talált több vonatot.") }
            }
        }
        .compactPage()
        // The search field above already brings its own margin, and the filter needs no full row.
        .contentMargins(.top, 0, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 1)
        .refreshable { await model.load(app.core, app.location.here) }
    }

    private func summary(_ total: Int) -> String {
        if let station = model.station { return station.stationName }
        if !query.isEmpty { return "\(model.rows.count) találat" }
        return "\(group == nil ? total : model.rows.count) vonat úton"
    }

    private var sections: [(title: String, rows: [TrainRow])] {
        let followed = app.core.ride.isActive ? app.core.ride.journey?.tripId : nil
        let mine = model.rows.filter { $0.vehicle.tripId == followed }
        let rows = model.rows.filter { $0.vehicle.tripId != followed }
        let parts: [(String, [TrainRow])]
        if model.station != nil {
            parts = [
                ("Következő vonatok", rows.filter { $0.stationCall?.passed == false }),
                ("Már elmentek innen", rows.filter { $0.stationCall?.passed == true }),
                ("Egyéb találatok", rows.filter { $0.stationCall == nil }),
            ]
        } else if app.location.here != nil {
            let near = rows.filter(\.isNear)
            parts = [("A közelben", near), (near.isEmpty ? "Távolság szerint" : "Távolabb", rows.filter { !$0.isNear })]
        } else {
            parts = [("Úton lévő vonatok", rows)]
        }
        return ([("Követett vonat", mine)] + parts).filter { !$0.1.isEmpty }.map { (title: $0.0, rows: $0.1) }
    }
}

private struct TrainRowLabel: View {
    let row: TrainRow
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        badge
                        Spacer()
                        distance
                    }
                    place(lines: 5)
                }
            } else {
                HStack(spacing: 12) {
                    badge
                    place(lines: 2)
                    distance
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var badge: some View { RouteBadge(row.train.shortName, color: row.vehicle.routeColor) }

    @ViewBuilder
    private var distance: some View {
        if let distance = row.distanceMeters { Text(formatMeters(distance)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
    }

    private func place(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.originName.map { .way($0, row.vehicle.headsign) } ?? row.vehicle.headsign).lineLimit(lines)
            HStack(spacing: 8) {
                if let delay = row.delaySeconds { DelayText(minutes: delayMinutes(seconds: delay)) }
                if let extras = row.extras {
                    ForEach(extras.listRowFeatures.prefix(5), id: \.self) {
                        Image(systemName: $0.symbol).foregroundStyle(.secondary).accessibilityLabel($0.label)
                    }
                }
            }
            .font(.caption.weight(.medium))
            let call = row.stationCall.map { "\($0.stationName): \(Budapest.clock($0.time))\($0.passed ? ", elment" : "")" }
            // A ticket is for one train: two of them may run the same way.
            let number = row.train.group == .longDistance ? row.train.trainNumber : nil
            let facts = [number, call ?? row.vehicle.placeText].compactMap { $0 }
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One train: delay, services on board and every stop.
struct TrainScreen: View {
    @Environment(AppModel.self) private var app
    let train: ActiveTrain
    @State private var detail = Loadable<TrainDetail>.loading
    @State private var showsPassed = false
    @State private var isStale = false

    var body: some View {
        ZStack {
            switch detail {
            case .loading:
                PlaceholderTrip(label: "Vonat adatainak betöltése", color: RouteColors.hex(train.shortName, api: train.vehicle.routeColor))
            case .failed(let message): FailureView(title: "Nem sikerült betölteni a vonatot", message: message) { await load(fresh: true) }
            case .ready(let detail): list(detail)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                TripTitle(badge: RouteBadge(train.shortName, color: train.vehicle.routeColor, size: .small), headsign: train.vehicle.headsign)
            }
        }
        .bottomBar {
            if detail.value != nil { FollowButton(vehicle: train.vehicle) }
        }
        .settles([detail.stage, detail.value?.alerts.count ?? 0, detail.value?.extras == nil ? 0 : 1])
        .whileVisible {
            while !Task.isCancelled {
                await load(fresh: false)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// "Stadler KISS, 815 022"
    private var unit: String? {
        let parts = [train.model, train.readablePlate].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func list(_ detail: TrainDetail) -> some View {
        List {
            if isStale { StaleRow() }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text([TrainCatalog.properName(detail.trainName) ?? train.categoryName, train.trainNumber]
                        .compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    DelayText(minutes: detail.delaySeconds.map { delayMinutes(seconds: $0) }).font(.title3.weight(.semibold))
                    Text(detail.currentStopName.map { detail.approachesStop ? "Következő: \($0)" : "Most itt áll: \($0)" } ?? "Nincs élő helyadat").font(.subheadline).foregroundStyle(.secondary)
                    if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if !detail.alerts.isEmpty {
                Section { ForEach(detail.alerts, id: \.self) { alert in Label { Text(alert) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(ArrivalStatus.slightDelay.color) }.font(.subheadline) } }
            }
            if let extras = detail.extras, !extras.isEmpty { services(extras) }
            stops(detail)
        }
        .compactPage()
        .timelineList()
        .refreshable { await load(fresh: true) }
    }

    private func services(_ extras: TrainExtras) -> some View {
        // Folded, so the stops stay on the first screen.
        Section { DisclosureGroup { serviceRows(extras) } label: { servicesLabel(extras) } }
    }

    private func servicesLabel(_ extras: TrainExtras) -> some View {
        // Two kinds of pass share a symbol.
        let symbols = extras.features.map(\.feature.symbol).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return HStack(spacing: 8) {
            Text("A vonaton")
            Spacer(minLength: 8)
            ForEach(symbols.prefix(5), id: \.self) { Image(systemName: $0).font(.footnote).foregroundStyle(.secondary) }
            if symbols.count > 5 { Text("+\(symbols.count - 5)").font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A vonaton: \(extras.features.count) szolgáltatás")
    }

    @ViewBuilder
    private func serviceRows(_ extras: TrainExtras) -> some View {
        ForEach(extras.features, id: \.self) { info in
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.feature.label)
                    if let stretch = info.stretch { Text("Csak itt: \(stretch)").font(.caption).foregroundStyle(.secondary) }
                }
            } icon: {
                Image(systemName: info.feature.symbol).foregroundStyle(Color.brand)
            }
            .font(.subheadline)
        }
        ForEach(extras.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
        if let days = extras.runningDays { Label(days, systemImage: "calendar").font(.footnote).foregroundStyle(.secondary) }
    }

    private func stops(_ detail: TrainDetail) -> some View {
        let passed = detail.stops.firstIndex { $0.state != .passed } ?? 0
        let from = showsPassed || passed < 2 ? 0 : passed - 1
        return Section(titled: "Megállók") {
            if passed >= 2 { PassedStopsButton(count: passed - 1, isOpen: $showsPassed) }
            ForEach(Array(detail.stops.enumerated().dropFirst(from)), id: \.offset) { index, stop in
                let isEnd = index == detail.stops.count - 1
                TimelineRow(
                    stop: TimelineStop(
                        id: index, name: stop.name,
                        mark: stop.state == .current ? .vehicle : stop.state == .passed ? .passed : isEnd ? .end : .upcoming,
                        time: stop.predicted ?? stop.scheduled, scheduled: stop.predicted == nil ? nil : stop.scheduled,
                        note: stop.isAbroad ? "Külföldi szakasz, csak menetrend" : stop.isExtension ? "Csak menetrend" : isEnd ? "Végállomás" : nil,
                        isStale: isStale, isBehind: stop.state == .current && detail.approachesStop
                    ),
                    color: train.vehicle.routeColor, symbol: "train.side.front.car", isFirst: index == from, isLast: isEnd
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
            }
        }
    }

    private func load(fresh: Bool) async {
        guard let base = await app.core.trains.detail(train, fresh: fresh) else {
            guard !Task.isCancelled else { return }
            if detail.value == nil { detail = .failed("A vonat adatai most nem érhetők el.") } else { isStale = true }
            return
        }
        isStale = false
        // Alerts and services come from elsewhere and push the stops down: the first time a moment's wait for them.
        let early = detail.value == nil ? Task {
            try await Task.sleep(for: .seconds(1.2))
            if detail.value == nil { detail = .ready(base) }
        } : nil
        detail = .ready(await app.core.trains.extended(base, of: train, fresh: fresh))
        early?.cancel()
    }
}
