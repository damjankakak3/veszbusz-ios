import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class HomeModel {
    private(set) var favorites: [TransitStop]?
    /// Without favourites the nearest stops stand in for them; nil until they are known.
    private(set) var nearby: [TransitStop]?
    private(set) var boards: [String: DepartureBoard] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private var due: [String: Date] = [:]
    @ObservationIgnored private var failures: [String: Int] = [:]

    /// When the oldest of the departures on screen arrived.
    var loadedAt: Date? { shown.compactMap { boards[$0.id]?.loadedAt }.min() }

    /// The stops with departures on the page.
    var shown: [TransitStop] {
        guard let favorites else { return [] }
        return favorites.isEmpty ? nearby ?? [] : favorites
    }

    /// What decides where the cards stand: the stops, and the departures or the lack of them in each.
    func layout(_ now: Date) -> [String] {
        shown.flatMap { stop in
            let next = boards[stop.id].map { $0.isSpent(now) ? [] : $0.upcoming(now).prefix(3).map(\.tripId) }
            return [stop.id, stop.detail ?? "", failed.contains(stop.id) ? "failed" : ""] + (next ?? ["loading"])
        } + [nearby == nil ? "looking" : ""]
    }

    /// Only where the app may know the place already: opening it asks for nothing.
    func lookAround(_ core: AppCore, _ location: LocationService) async {
        guard favorites?.isEmpty == true, location.isReady else { return }
        guard let fix = await location.current(maxAge: 60) else { return nearby = nearby ?? [] }
        let found = await core.stops.around(GeoPt(lat: fix.lat, lon: fix.lon))
        guard !Task.isCancelled else { return }
        for stop in found where boards[stop.id] == nil { boards[stop.id] = await core.stops.cachedBoard(stop.id) }
        await load(found.map(\.id).filter { boards[$0] == nil }, core, force: false)
        guard !Task.isCancelled else { return }
        // The very nearest is often a platform from which nothing leaves at this hour.
        let leaving = found.filter { boards[$0.id].map { !$0.upcoming(Date()).isEmpty } ?? true }
        nearby = Array((leaving.isEmpty ? found : leaving).prefix(3))
    }

    func watch(_ core: AppCore) async {
        for await _ in core.database.changes(.favorites, .stops) {
            let known = (try? await core.database.favorites()) ?? favorites
            // What was known last time comes up together with the stops themselves.
            for stop in known ?? [] where boards[stop.id] == nil { boards[stop.id] = await core.stops.cachedBoard(stop.id) }
            favorites = known ?? []
        }
    }

    /// Keeps every favourite fresh, a few at a time so a slow stop holds up nobody.
    func refresh(_ core: AppCore) async {
        // Starting over, perhaps because the network is back.
        for id in failed { due[id] = nil }
        while !Task.isCancelled {
            let now = Date()
            let waiting = shown.filter { (due[$0.id] ?? .distantPast) <= now }.map(\.id)
            await load(waiting, core, force: false)
            let next = shown.compactMap { due[$0.id] }.min() ?? now.addingTimeInterval(30)
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
        }
    }

    func reload(_ core: AppCore) async { await load(shown.map(\.id), core, force: true) }

    private func load(_ ids: [String], _ core: AppCore, force: Bool) async {
        await withTaskGroup(of: (String, Result<DepartureBoard, any Error>).self) { group in
            var rest = ids.makeIterator()
            func addNext() {
                guard let id = rest.next() else { return }
                group.addTask {
                    do { return (id, .success(try await core.stops.board(id, force: force))) } catch { return (id, .failure(error)) }
                }
            }
            for _ in 0..<4 { addNext() }
            for await (id, result) in group {
                switch result {
                case .success(let board):
                    StopHeadings.shared.learn(board, at: id)
                    boards[id] = board
                    StopModel.known[id] = board
                    failed.remove(id)
                    failures[id] = nil
                    due[id] = Date().addingTimeInterval(Double(board.refreshAfterMs) / 1_000)
                case .failure(let error) where !error.isCancellation:
                    failed.insert(id)
                    failures[id, default: 0] += 1
                    due[id] = Date().addingTimeInterval(Double(error.retrySeconds(after: failures[id] ?? 1)))
                case .failure: break
                }
                addNext()
            }
        }
    }
}

struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    @State private var model = HomeModel()
    @State private var renamed: TransitStop?
    @State private var isReordering = false
    /// The favourite taken off last, for a few seconds.
    @State private var removed: Removed?

    private struct Removed: Equatable {
        let stop: TransitStop
        /// How they stood before it.
        let order: [String]
        /// Which one it stood above.
        let next: String?
    }

    var body: some View {
        // Everything at once, a moment after the start: one after the other they would push each other down.
        let isRead = model.favorites != nil && app.recents != nil
        List {
            if isRead {
                if !app.isOnline { OfflineRow(loadedAt: model.loadedAt).listRowBackground(Color.clear) }
                if let pinned = app.core.pins.active { PinnedRoutineSection(pinned: pinned) }
                favorites
                rest(app.recents ?? [])
            }
        }
        .opacity(isRead ? 1 : 0)
        .animation(.smooth(duration: 0.25), value: isRead)
        .listSectionSpacing(14)
        .navigationTitle("VezBusz")
        .toolbar { buttons }
        .settles(order)
        .refreshable { await model.reload(app.core) }
        .task { await model.watch(app.core) }
        .whileVisible([model.favorites?.isEmpty == true, app.location.isReady]) { await model.lookAround(app.core, app.location) }
        .whileVisible(model.shown.map(\.id)) { await model.refresh(app.core) }
        .sheet(item: $renamed) { RenameSheet(stop: $0) }
        .sheet(isPresented: $isReordering) { ReorderSheet(stops: model.favorites ?? []) }
    }

    /// What stands on the page and in which order. Apart from the page, as are the buttons: in one
    /// expression they are too much for Xcode 26.3.
    private var order: [String] {
        var ids: [String] = model.layout(now)
        ids.append(app.core.pins.active?.presetId ?? "")
        ids.append(removed?.stop.id ?? "")
        for stop in app.recents ?? [] { ids.append(stop.id) }
        return ids
    }

    @ToolbarContentBuilder
    private var buttons: some ToolbarContent {
        if (model.favorites?.count ?? 0) > 1 {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Sorrend", systemImage: "arrow.up.arrow.down") { isReordering = true }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { app.sheet = .settings } label: {
                if let user = app.core.account.user {
                    Avatar(name: user.name ?? user.email ?? "?", url: user.photoURL, size: 28)
                } else {
                    Image(systemName: "gearshape")
                }
            }
            .accessibilityLabel("Beállítások")
        }
    }

    @ViewBuilder
    private func rest(_ recents: [TransitStop]) -> some View {
        Section {
            NavigationLink(value: Screen.nearby) { TileRow(title: "Közeli megállók", symbol: "location.fill") }
            NavigationLink(value: Screen.planner) { TileRow(title: "Útvonaltervezés", symbol: "map.fill") }
        }
        if !recents.isEmpty {
            Section(titled: "Legutóbbi keresések") {
                ForEach(recents) { stop in
                    NavigationLink(value: Screen.stop(stop)) { StopLabel(stop: stop) }
                        .swipeActions {
                            Button("Törlés", systemImage: "trash", role: .destructive) {
                                Task { try? await app.core.database.removeRecent(stop.id) }
                            }
                            .tint(.red)
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var favorites: some View {
        if let favorites = model.favorites {
            // Both sides of a road carry the same name.
            let names = Dictionary(favorites.map { ($0.title, 1) }, uniquingKeysWith: +)
            ForEach(favorites) { stop in
                if let removed, removed.next == stop.id { undo(removed) }
                Section {
                    FavoriteRow(stop: stop, board: model.boards[stop.id], hasFailed: model.failed.contains(stop.id), showsWay: names[stop.title] ?? 0 > 1)
                        .contextMenu {
                            Button("Átnevezés", systemImage: "pencil") { renamed = stop }
                            Button("Eltávolítás", systemImage: "star.slash", role: .destructive) { remove(stop) }.tint(.red)
                        }
                        .swipeActions {
                            Button("Eltávolítás", systemImage: "star.slash", role: .destructive) { remove(stop) }.tint(.red)
                            Button("Átnevezés", systemImage: "pencil") { renamed = stop }.tint(.brandFill)
                        }
                }
            }
            if let removed, !favorites.contains(where: { $0.id == removed.next }) { undo(removed) }
            if favorites.isEmpty, app.location.isReady, model.nearby?.isEmpty != true {
                around
            } else if favorites.isEmpty {
                ContentUnavailableView {
                    Label("Még nincs kedvenc megálló", systemImage: "star")
                } description: {
                    Text("Keress rá egy megállóra, és koppints a csillagra. Utána itt lesznek az indulásai.")
                } actions: {
                    Button("Megálló keresése") { app.tab = .search }.mainButton()
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder
    private var around: some View {
        Section {
            if let nearby = model.nearby {
                ForEach(nearby) { stop in
                    FavoriteRow(
                        stop: stop, board: model.boards[stop.id], hasFailed: model.failed.contains(stop.id),
                        distance: app.location.here.map { stop.distance(fromLat: $0.lat, lon: $0.lon) }, showsWay: true
                    )
                    .contextMenu { Button("Kedvencekhez adás", systemImage: "star") { Task { await app.toggleFavorite(stop) } } }
                    .swipeActions { Button("Kedvencekhez adás", systemImage: "star") { Task { await app.toggleFavorite(stop) } }.tint(.brandFill) }
                }
            } else {
                PlaceholderRows("Megállók keresése a közelben", count: 3) { PlaceholderLabel(index: $0, hasBadge: false) }
            }
        } header: {
            Text("A közelben").textCase(nil)
        } footer: {
            Text("Nyisd meg a megállót, és koppints a csillagra. Onnantól az lesz itt.")
        }
    }

    private func remove(_ stop: TransitStop) {
        let order = (model.favorites ?? []).map(\.id)
        let next = order.firstIndex(of: stop.id).flatMap { order.dropFirst($0 + 1).first }
        Task {
            guard await app.edit({ try await $0.removeFavorite(stop.id) }) else { return }
            withAnimation { removed = Removed(stop: stop, order: order, next: next) }
        }
    }

    private func undo(_ removed: Removed) -> some View {
        Section {
            HStack {
                Text("„\(removed.stop.title)” eltávolítva").foregroundStyle(.secondary)
                Spacer()
                Button("Visszavonás") {
                    Task {
                        let isBack = await app.edit {
                            try await $0.addFavorite(removed.stop)
                            try await $0.reorderFavorites(removed.order)
                        }
                        if isBack { withAnimation { self.removed = nil } }
                    }
                }
            }
            .font(.subheadline)
        }
        .task(id: removed.stop.id) {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { withAnimation { self.removed = nil } }
        }
    }
}

/// A stop with what leaves next.
private struct FavoriteRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    @Environment(\.dynamicTypeSize) private var textSize
    let stop: TransitStop
    let board: DepartureBoard?
    let hasFailed: Bool
    var distance: Double?
    /// Tells the two sides of a road apart. Who starred only one of them has done that already.
    var showsWay = false

    var body: some View {
        NavigationLink(value: Screen.stop(stop)) {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(stop.title).font(.headline)
                        if let distance {
                            Spacer(minLength: 8)
                            Text(formatMeters(distance)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    if showsWay, let way = stop.detail { Text(way).font(.subheadline).foregroundStyle(.secondary).lineLimit(textSize.isAccessibilitySize ? 4 : 2) }
                }
                departures
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var departures: some View {
        if let board = board?.settled(now), !board.isSpent(now) {
            let next = Array(board.upcoming(now).prefix(3))
            if next.isEmpty {
                note(board.isTimetable ? "Ma már nem indul innen járat" : "\(board.later == nil ? "Egy" : "Hat") órán belül nem indul innen járat", "moon.zzz")
            }
            if !next.isEmpty { brief(next) }
            // Without a network it is said once, above them all.
            if hasFailed, app.isOnline { note("Nem friss adat", "clock.arrow.circlepath") }
        } else if hasFailed {
            if app.isOnline {
                note("Az indulások most nem érhetők el", "wifi.exclamationmark")
            } else {
                note("Az indulásokhoz internet kell", "wifi.slash")
            }
        } else {
            // As tall as what comes, so the cards below stay where they are.
            PlaceholderRows("Indulások betöltése", count: 1) { _ in
                brief((0..<3).map { StopArrival(tripId: "\($0)", routeShortName: "133E", routeColor: "9A9AA0", headsign: "", live: now.addingTimeInterval(400)) })
            }
        }
    }

    /// Two of them always, a third where the line has room for it.
    /// Not ViewThatFits: before iOS 26 that builds a ForEach on the render thread during animations, and Swift stops the app there.
    private func brief(_ next: [StopArrival]) -> some View {
        ChipLine(always: 2) {
            ForEach(Array(next.enumerated()), id: \.element.rowId) { index, arrival in
                // "holnap" once: what comes after it is not today either.
                let isNewDay = index == 0 || !Budapest.calendar.isDate(next[index - 1].effectiveArrival, inSameDayAs: arrival.effectiveArrival)
                ArrivalChip(arrival: arrival, saysDay: isNewDay)
            }
        }
        .clipped()
    }

    private func note(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).labelStyle(.note).font(.footnote).foregroundStyle(.secondary)
    }
}

/// Name, direction and lines of a stop in a list.
struct StopLabel: View {
    let stop: TransitStop
    var distance: Double?
    var showsLines = true
    var showsWay = true
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let isLarge = textSize.isAccessibilitySize, hasLines = showsLines && !stop.routeShortNames.isEmpty
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.title).lineLimit(isLarge ? 4 : 2)
                // The code only helps where nothing else tells two stops apart.
                if showsWay, let detail = hasLines ? stop.whereabouts : stop.detail ?? (stop.customName == nil ? stop.shortCode : nil) {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(isLarge ? 3 : 1)
                }
                if isScheduledV2StopId(stop.id) {
                    Label("Csak menetrend", systemImage: "clock").labelStyle(.note).font(.caption2).foregroundStyle(.secondary)
                }
                if hasLines { StopLines(stop: stop).padding(.top, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let distance { Text(formatMeters(distance)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .onAppear { StopHeadings.shared.want(stop) }
    }
}

/// The lines of a stop as small badges, and how many more there are.
struct StopLines: View {
    let stop: TransitStop
    var limit = 8

    var body: some View {
        let names = stop.routeShortNames, isRegional = isScheduledV2StopId(stop.id)
        BadgeFlow(spacing: 4) {
            ForEach(Array(names.prefix(limit).enumerated()), id: \.offset) { index, name in
                // Numbers outside Budapest are not BKK's, and must not look like them.
                RouteBadge(name, color: isRegional ? RouteColors.regional : stop.routeColors[safe: index], size: .small)
            }
            if names.count > limit {
                Text("+\(names.count - limit)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 3).padding(.vertical, 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Járatok: \(names.joined(separator: ", "))")
    }
}

private struct RenameSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let stop: TransitStop
    @State private var name = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Egyéni név", text: $name, prompt: Text("pl. Munka, Otthon")).focused($isFocused).onSubmit(save)
                } footer: {
                    Text("Eredeti név: \(stop.name)")
                }
                if stop.customName != nil { Button("Egyéni név törlése", role: .destructive) { save(nil) } }
            }
            .compactPage()
            .navigationTitle("Megálló átnevezése")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Mégsem") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Mentés", action: save) }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            name = stop.customName ?? ""
            isFocused = true
        }
        // Stops the typing at the limit, instead of cutting the name when it is saved.
        .onChange(of: name) { if name.count > Self.longestName { name = String(name.prefix(Self.longestName)) } }
    }

    private static let longestName = 40

    private func save() {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        save(text.isEmpty ? nil : text)
    }

    private func save(_ name: String?) {
        Task { await app.edit { try await $0.renameFavorite(stop.id, to: name) } }
        dismiss()
    }
}

private struct ReorderSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var stops: [TransitStop]

    var body: some View {
        NavigationStack {
            List {
                ForEach(stops) { StopLabel(stop: $0, showsLines: false) }
                    .onMove { stops.move(fromOffsets: $0, toOffset: $1) }
            }
            .compactPage()
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Kedvencek sorrendje")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Mégsem") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kész") {
                        let ids = stops.map(\.id)
                        Task { await app.edit { try await $0.reorderFavorites(ids) } }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Finds the stop the rider stands at, or offers the ones around.
struct NearbyScreen: View {
    @Environment(AppModel.self) private var app
    @State private var state = Loadable<[TransitStop]>.loading
    @State private var attempt = 0
    /// Coming back from a stop runs the task again, but keeps the list.
    @State private var handled = -1
    @State private var weakAccuracy: Double?

    var body: some View {
        ZStack {
            switch state {
            case .loading:
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Megállók keresése a közelben").foregroundStyle(.secondary)
                }
            case .failed(let message):
                if app.location.isDenied || app.location.isCoarse {
                    LocationDeniedView()
                } else {
                    FailureView(title: "Nem sikerült megállót találni", message: message, symbol: "mappin.slash") { attempt += 1 }
                }
            case .ready(let stops):
                List {
                    Section {
                        ForEach(stops) { stop in
                            NavigationLink(value: Screen.stop(stop)) {
                                StopLabel(stop: stop, distance: app.location.here.map { stop.distance(fromLat: $0.lat, lon: $0.lon) })
                            }
                        }
                    } header: {
                        Text("Távolság szerint").textCase(nil)
                    } footer: {
                        if let weakAccuracy {
                            Text("A GPS most csak kb. \(Int((weakAccuracy / 10).rounded()) * 10) méterre pontos, ezért lehet, hogy nem a legközelebbi megálló van elöl.")
                        }
                    }
                }
                .compactPage()
            }
        }
        .navigationTitle("Közeli megállók")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Frissítés", systemImage: "arrow.clockwise") { attempt += 1 } }
        .settles(state.stage)
        .task(id: attempt) { await find() }
        // Back from the system settings with the permission given.
        .onChange(of: app.location.isReady) { _, ready in if ready, case .failed = state { attempt += 1 } }
    }

    private func find() async {
        guard attempt != handled || state.value == nil else { return }
        handled = attempt
        state = .loading
        guard await app.location.authorize() else {
            return state = .failed("A közeli megállókhoz engedélyezd a helymeghatározást, vagy keress név szerint.")
        }
        guard let fix = RideFinder.mostAccurate(await app.location.trace(seconds: 2)) else {
            return state = .failed("Nem sikerült meghatározni a helyzetet. Metróban és alagútban nincs GPS: ott név szerint keress.")
        }
        weakAccuracy = RideFinder.isWeak(fix) ? fix.accuracyMeters : nil
        do {
            switch try await app.core.finder.stop(fix) {
            case .found(let stop):
                try? await app.core.database.addRecent(stop)
                state = .ready([stop])
                app.push(.stop(stop))
            case .pick(let stops): state = .ready(stops)
            case .nothing: state = .failed("Nincs megálló a közelben.")
            }
        } catch {
            state.fail(error)
        }
    }
}

struct LocationDeniedView<Actions: View>: View {
    @Environment(AppModel.self) private var app
    @ViewBuilder var actions: Actions

    private var isCoarse: Bool { app.location.isCoarse && !app.location.isDenied }

    var body: some View {
        ContentUnavailableView {
            Label(isCoarse ? "A helyzet csak hozzávetőleges" : "Nincs helymeghatározás", systemImage: "location.slash")
        } description: {
            Text(isCoarse
                ? "A Beállításokban, a helymeghatározásnál engedélyezd a pontos helyzetet is."
                : "Engedélyezd a VezBusznak a Beállításokban.")
        } actions: {
            AppSettingsButton().sideButton()
            actions
        }
    }
}

extension LocationDeniedView where Actions == EmptyView {
    init() { self.init { EmptyView() } }
}

/// The app's own page in the system settings, where a refused permission can be given.
struct AppSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Beállítások megnyitása") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }
}
