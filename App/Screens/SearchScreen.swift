import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class SearchModel {
    private(set) var stops: [TransitStop] = []
    private(set) var routes: [TransitRoute] = []
    private(set) var isSearching = false
    private(set) var error: String?
    /// What the results on screen belong to.
    private(set) var searched = ""

    private enum Answer: Sendable {
        case budapest(Result<[TransitStop], any Error>), rural(Result<[TransitV2Stop], any Error>), lines(Result<[TransitRoute], any Error>)
    }

    /// A line's number: short, with a digit in it ("7", "4-6", "M3", "S70").
    static func looksLikeRoute(_ query: String) -> Bool {
        (1...5).contains(query.count) && query.contains(where: \.isNumber)
    }

    @ObservationIgnored private var rural: [TransitStop] = []

    func search(_ text: String, _ core: AppCore) async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        guard query.count >= 2 || Self.looksLikeRoute(query) else {
            stops = []
            routes = []
            searched = ""
            return isSearching = false
        }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }

        // Each source shows up as it answers: the slowest must not hold back the others.
        let byName = query.count >= 2, byNumber = Self.looksLikeRoute(query)
        if !byName { stops = [] }
        if !byNumber { routes = [] }
        // Those from outside Budapest come later. Until then the ones found for the word so far stay, if they still fit.
        var rural = rural.filter { $0.name.localizedStandardContains(query) }
        var budapest: [TransitStop]?, failure: (any Error)?
        await withTaskGroup(of: Answer.self) { group in
            if byName {
                group.addTask { .budapest(await Result.awaiting { try await core.stops.search(query) }) }
                group.addTask { .rural(await Result.awaiting { try await core.backend.searchRegionalStops(query) }) }
            }
            if byNumber { group.addTask { .lines(await Result.awaiting { try await core.vehicles.lines(numbered: query) }) } }
            for await answer in group {
                guard !Task.isCancelled else { return }
                switch answer {
                case .budapest(let found):
                    budapest = (try? found.get()) ?? []
                    if case .failure(let error) = found { failure = error }
                case .rural(let found):
                    rural = ((try? found.get()) ?? []).map(TransitStop.init)
                    if case .failure(let error) = found { failure = failure ?? error }
                case .lines(let found):
                    routes = Array(((try? found.get()) ?? []).prefix(5))
                    if case .failure(let error) = found { failure = failure ?? error }
                }
                // Budapest leads the list, so it waits for that one.
                if let budapest { stops = budapest + rural.prefix(25) }
                if !stops.isEmpty || !routes.isEmpty { searched = query }
            }
        }
        guard !Task.isCancelled else { return }
        if stops.isEmpty, routes.isEmpty, let failure { error = failure.userMessage }
        self.rural = rural
        searched = query
        isSearching = false
    }
}

extension Result where Failure == any Error {
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

extension TransitStop {
    init(_ stop: TransitV2Stop) {
        self.init(
            id: stop.globalStopId, name: stop.name, lat: stop.lat, lon: stop.lon,
            direction: stop.city.isEmpty ? nil : stop.city, routeShortNames: stop.routeShortNames
        )
    }
}

struct SearchScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model = SearchModel()
    @State private var text = ""

    var body: some View {
        List {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                Section {
                    NavigationLink(value: Screen.nearby) {
                        Label { Text("Közeli megállók") } icon: { SymbolTile(symbol: "location.fill") }
                    }
                }
                if let recents = app.recents, !recents.isEmpty {
                    Section(titled: "Legutóbbi keresések") {
                        ForEach(recents) { stop in
                            row(stop) { app.push(.stop(stop)) }
                                .swipeActions {
                                    Button("Törlés", systemImage: "trash", role: .destructive) {
                                        Task { try? await app.core.database.removeRecent(stop.id) }
                                    }
                                    .tint(.red)
                                }
                        }
                    }
                }
            } else {
                results
            }
        }
        .navigationTitle("Keresés")
        .settles([text.isEmpty, model.stops.isEmpty, model.routes.isEmpty, model.error == nil, model.isSearching && model.stops.isEmpty && model.routes.isEmpty])
        .searchable(text: $text, placement: fieldPlacement, prompt: "Megálló vagy járat")
        .modifier(KeepsTitleBar())
        .autocorrectionDisabled()
        .task(id: "\(text)|\(app.reconnections)") { await model.search(text, app.core) }
    }

    /// The tab bar holds the field from iOS 26; before that it stays under the title.
    private var fieldPlacement: SearchFieldPlacement {
        if #available(iOS 26, *) { .automatic } else { .navigationBarDrawer(displayMode: .always) }
    }

    @ViewBuilder
    private var results: some View {
        if !model.routes.isEmpty {
            Section(titled: "Járatok") {
                ForEach(model.routes) { route in
                    NavigationLink(value: Screen.line(route)) { RouteLabel(route: route) }
                }
            }
        }
        if !model.stops.isEmpty {
            Section(titled: "Megállók") {
                ForEach(model.stops) { stop in
                    row(stop, distance: distance(stop)) { open(stop) }
                }
            }
        }
        if model.stops.isEmpty, model.routes.isEmpty {
            Group {
                if model.isSearching {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let error = model.error {
                    ContentUnavailableView("Nem sikerült keresni", systemImage: "wifi.exclamationmark", description: Text(error))
                } else if !model.searched.isEmpty {
                    ContentUnavailableView(
                        "Nincs találat", systemImage: "magnifyingglass", description: Text("Próbáld a megálló nevének egy részletével vagy a járat számával.")
                    )
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private func row(_ stop: TransitStop, distance: Double? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                StopLabel(stop: stop, distance: distance)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func distance(_ stop: TransitStop) -> Double? {
        guard let here = app.location.here, stop.hasCoordinates else { return nil }
        return stop.distance(fromLat: here.lat, lon: here.lon)
    }

    private func open(_ stop: TransitStop) {
        Task { try? await app.core.database.addRecent(stop) }
        app.push(.stop(stop))
    }
}

/// With the field in the tab bar the title bar would go away, and the back button of the page
/// one returns from would fade out over the results.
private struct KeepsTitleBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.navigationBarTitleDisplayMode(.inline).searchPresentationToolbarBehavior(.avoidHidingContent)
                .contentMargins(.top, 8, for: .scrollContent)
        } else {
            content
        }
    }
}

/// A line in a list: number, what it is and where it goes.
struct RouteLabel: View {
    let route: TransitRoute

    var body: some View {
        HStack(spacing: 12) {
            RouteBadge(route.shortName, color: route.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(route.description.isEmpty ? route.kindName : ends).lineLimit(2)
                if !route.description.isEmpty { Text(route.kindName).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// FUTÁR separates the two ends with a bar.
    private var ends: String {
        route.description.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " – ")
    }
}

/// Every stop of a line in both directions, with the lines to change to.
struct LineScreen: View {
    @Environment(AppModel.self) private var app
    let route: TransitRoute
    @State private var source = Loadable<RouteLineSource>.loading
    @State private var isSwapped = false

    var body: some View {
        ZStack {
            switch source {
            case .loading:
                PlaceholderTrip(label: "Megállók betöltése", color: RouteColors.hex(route.shortName, api: route.color), hasStatus: false)
            case .failed(let message): FailureView(title: "Nem sikerült betölteni a járatot", message: message) { await load() }
            case .ready(let source):
                if let line = RouteLineLayout(source: source, swapped: isSwapped) {
                    list(line)
                } else {
                    ContentUnavailableView("Ehhez a járathoz nincs megállólista", systemImage: "list.bullet")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    RouteBadge(route.shortName, color: route.color, size: .small)
                    Text(route.kindName).font(.headline)
                }
            }
            // There while loading: a button that turns up later makes the bar hop.
            if source.value == nil || hasWayBack {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Irány megfordítása", systemImage: "arrow.up.arrow.down") { withAnimation { isSwapped.toggle() } }.disabled(!hasWayBack)
                }
            }
        }
        .settles(source.stage)
        .task { if source.value == nil { await load() } }
    }

    private var hasWayBack: Bool { source.value.flatMap { RouteLineLayout(source: $0, swapped: false) }?.backwardHeadsign != nil }

    private func list(_ line: RouteLineLayout) -> some View {
        let rows = line.forwardRows
        return List {
            Section {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if let stop = row.forward ?? row.backward {
                        Button { app.push(.stop(stop)) } label: { self.row(row, isFirst: index == 0, isLast: index == rows.count - 1) }
                            .buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
                            .contextMenu {
                                if row.forward != nil, let other = row.backward, let headsign = line.backwardHeadsign {
                                    Button("Másik irány: \(headsign) felé", systemImage: "arrow.up.arrow.down") { app.push(.stop(other)) }
                                }
                            }
                    }
                }
            } header: {
                Text("\(line.forwardHeadsign) felé · \(rows.count) megálló").textCase(nil)
            }
        }
        .compactPage()
        .timelineList()
        .sensoryFeedback(.selection, trigger: isSwapped)
    }

    private func row(_ row: RouteLineRow, isFirst: Bool, isLast: Bool) -> some View {
        TimelineRow(
            stop: TimelineStop(id: 0, name: row.name, mark: row.isTerminus ? .end : .upcoming, note: row.isTerminus ? "Végállomás" : nil),
            color: RouteColors.hex(route.shortName, api: route.color), isFirst: isFirst, isLast: isLast
        ) {
            if !row.transfers.isEmpty {
                BadgeFlow(spacing: 4) {
                    ForEach(row.transfers.prefix(6), id: \.self) { RouteBadge($0.shortName, color: $0.color, size: .small) }
                    if row.transfers.count > 6 { Text("+\(row.transfers.count - 6)").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.top, 3)
            }
        }
        .contentShape(.rect)
    }

    private func load() async {
        do {
            var line = try await app.core.vehicles.line(route.id)
            line.add(await app.core.stops.railLines(at: line.patterns.flatMap(\.stops)))
            source = .ready(line)
        } catch {
            source.fail(error)
        }
    }
}
