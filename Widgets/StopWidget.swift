import AppIntents
import SwiftUI
import VeszBuszCore
import VeszBuszShared
import WidgetKit

/// Fetches for the widgets, which run apart from the app.
@MainActor
enum WidgetData {
    private static let core = try? AppCore(config: .app, databasePath: nil, store: MemoryStore(), secrets: MemoryStore())

    private static let kept = DefaultsStore(.standard)

    /// Without an answer the last one, while something in it is yet to leave.
    static func departures(_ id: String, only lines: [StopLine] = []) async -> Departures? {
        let key = (["departures_\(id)"] + lines.map { "\($0.routeId)_\($0.way)" }.sorted()).joined(separator: "_"), now = Date()
        let last: Departures? = kept.value(key).flatMap { (last: Departures) in last.upcoming(now).isEmpty ? nil : last }
        guard let core, let board = try? await core.stops.board(id) else { return last }
        var arrivals: [StopArrival]? = board.arrivals.only(lines)
        if arrivals?.isEmpty == true {
            // `later` holds the first few of any line, the chosen ones may come after them.
            arrivals = lines.isEmpty || board.isTimetable ? board.later : try? await core.stops.arrivals(id, minutesAhead: StopRepository.farthestMinutes).only(lines)
        }
        // Nothing within the hour, and what follows is not known: the last answer may still tell.
        if arrivals == nil, let last { return last }
        let fresh = Departures(arrivals: arrivals ?? [], fetchedAt: now)
        kept.setValue(key, fresh)
        return fresh
    }

    /// Side by side: a widget is given little time.
    static func boards(_ stops: some Collection<TransitStop>, only lines: [LineEntity] = []) async -> [StopEntry.Board] {
        let found = await withTaskGroup(of: (String, Departures?).self) { group in
            for stop in stops {
                // Those chosen for the stop before this one mean nothing here.
                let own = lines.filter { $0.stopId == stop.id }.map(\.line)
                group.addTask { (stop.id, await departures(stop.id, only: own)) }
            }
            var found: [String: Departures] = [:]
            for await (id, departures) in group { found[id] = departures }
            return found
        }
        return stops.map { .init(stop: $0, departures: found[$0.id]) }
    }

    static func search(_ query: String) async -> [TransitStop] { (try? await core?.stops.search(query)) ?? [] }
    static func lines(_ stopId: String) async throws -> [StopLine] { try await core?.stops.lines(stopId) ?? [] }
    static func headings(_ stops: [TransitStop]) async -> [String: [String]] { (try? await core?.stops.headings(stops)) ?? [:] }
}

/// What a stop's answer said, and when.
struct Departures: Codable {
    var arrivals: [StopArrival]
    var fetchedAt: Date

    /// Old estimates are worth less than the timetable.
    func upcoming(_ now: Date) -> [StopArrival] {
        isFresh(now) ? arrivals.catchable(now) : arrivals.map(\.asPlanned).catchable(now).sorted { $0.effectiveArrival < $1.effectiveArrival }
    }

    /// Older than this, a countdown would claim more than anyone knows.
    static let freshSeconds = 600.0
    func isFresh(_ now: Date) -> Bool { now.timeIntervalSince(fetchedAt) < Self.freshSeconds }
}

/// A stop to choose in the widget's settings: the favourites, or any by name.
struct StopEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Megálló"
    static let defaultQuery = StopQuery()

    var id: String
    var name: String
    var detail: String

    init(_ stop: TransitStop, _ headings: [String]?) {
        // The id carries the name: without the app's shared folder there is
        // nothing to look the stop up in.
        id = "\(stop.id)|\(stop.customName ?? stop.name)"
        name = stop.customName ?? stop.name
        detail = headingText(headings) ?? formatStopDirectionText(stop.direction, maxParts: 2).map { "\($0) felé" } ?? stop.routeShortNames.prefix(6).joined(separator: ", ")
    }

    init?(id: String) {
        guard let bar = id.firstIndex(of: "|") else { return nil }
        self.id = id
        name = String(id[id.index(after: bar)...])
        detail = ""
    }

    var stop: TransitStop {
        let stopId = String(id.prefix { $0 != "|" })
        // It may have been given another name since.
        return SharedContainer.favorites.first { $0.id == stopId } ?? TransitStop(id: stopId, name: name, lat: 0, lon: 0)
    }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(detail)") }
}

struct StopQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [StopEntity] { identifiers.compactMap(StopEntity.init(id:)) }
    func entities(matching string: String) async throws -> [StopEntity] { await described(Array(WidgetData.search(string).prefix(25))) }
    func suggestedEntities() async throws -> [StopEntity] { await described(SharedContainer.favorites) }

    private func described(_ stops: [TransitStop]) async -> [StopEntity] {
        let headings = await WidgetData.headings(stops)
        return stops.map { StopEntity($0, headings[$0.id]) }
    }
}

/// A line to choose in the widget's settings, in one direction.
struct LineEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Járat"
    static let defaultQuery = LineQuery()

    /// Carries all of it, as with the stop.
    var id: String
    var stopId: String
    var line: StopLine

    init(_ line: StopLine, at stopId: String) {
        id = [stopId, line.routeId, line.way, line.name, line.heading].joined(separator: "|")
        self.stopId = stopId
        self.line = line
    }

    init?(id: String) {
        let parts = id.components(separatedBy: "|")
        guard parts.count == 5 else { return nil }
        self.id = id
        stopId = parts[0]
        line = StopLine(routeId: parts[1], name: parts[3], way: parts[2], heading: parts[4])
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(line.name) · \(line.heading)") }
}

/// The lines of the stop chosen above, or of the favourite that stands in for it.
struct LineQuery: EntityQuery {
    @IntentParameterDependency<ChooseStopIntent>(\.$stop) var chosen

    func entities(for identifiers: [String]) async throws -> [LineEntity] { identifiers.compactMap(LineEntity.init(id:)) }

    func suggestedEntities() async throws -> [LineEntity] {
        guard let stop = chosen?.stop.stop ?? SharedContainer.favorites.first else { return [] }
        return try await WidgetData.lines(stop.id).map { LineEntity($0, at: stop.id) }
    }
}

struct ChooseStopIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Megálló"
    static let description = IntentDescription("Melyik megálló indulásait mutassa.")

    @Parameter(title: "Megálló") var stop: StopEntity?
    /// None: all of them.
    @Parameter(title: "Csak ezek a járatok") var lines: [LineEntity]?
}

struct RefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Frissítés"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult { .result() }
}

struct StopEntry: TimelineEntry {
    struct Board {
        var stop: TransitStop
        /// Nil: could not be loaded.
        var departures: Departures?
    }

    var date: Date
    var boards: [Board]

    /// Up for a minute: the middle of it is never far off.
    var now: Date { date.addingTimeInterval(30) }

    static func timeline(_ boards: [Board]) -> Timeline<StopEntry> {
        let now = Date(), failed = boards.allSatisfy { $0.departures?.isFresh(now) != true }
        // One entry a minute counts down without asking for new data. The system
        // may refresh much later than asked: until then clock times, and what
        // has left disappears.
        let minutes = Array(0..<10) + stride(from: 10, through: 60, by: 5)
        let entries = minutes.map { StopEntry(date: now.addingTimeInterval(Double($0) * 60), boards: boards) }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(boards.isEmpty ? 3_600 : failed ? 300 : 900)))
    }
}

struct StopProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StopEntry { .sample }

    func snapshot(for configuration: ChooseStopIntent, in context: Context) async -> StopEntry {
        // The gallery shows many at once, and would wait for the network.
        if context.isPreview { return .sample }
        return StopEntry(date: Date(), boards: await boards(configuration, context.family))
    }

    func timeline(for configuration: ChooseStopIntent, in context: Context) async -> Timeline<StopEntry> {
        let boards = await boards(configuration, context.family)
        // The control asks for its departure only when it is told to.
        ControlCenter.shared.reloadControls(ofKind: "next")
        return StopEntry.timeline(boards)
    }

    private func boards(_ configuration: ChooseStopIntent, _ family: WidgetFamily) async -> [StopEntry.Board] {
        await WidgetData.boards(configuration.stop.map { [$0.stop] } ?? Array(SharedContainer.favorites.prefix(family == .systemLarge ? 3 : 1)), only: configuration.lines ?? [])
    }
}

struct StopWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "stop", intent: ChooseStopIntent.self, provider: StopProvider()) { entry in
            StopWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Indulások")
        .description("Egy megálló következő járatai élőben.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}

private struct StopWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StopEntry

    var body: some View {
        if let board = entry.boards.first {
            Group {
                switch family {
                case .accessoryInline: inline(board)
                case .accessoryCircular: circular(board)
                case .accessoryRectangular: rectangular(board)
                case .systemLarge: StopBoards(entry: entry, rows: 9)
                default: StopBoard(board: board, now: entry.now, rows: family == .systemSmall ? 3 : 4, isWide: family != .systemSmall)
                }
            }
            .widgetURL(AppURL.stop(board.stop))
        } else if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "star").accessibilityLabel("Válassz megállót")
            }
        } else if family == .accessoryInline {
            Text("Válassz megállót")
        } else {
            VStack(spacing: 6) {
                Image(systemName: "star").font(.title2).foregroundStyle(Color.brand)
                Text("Válassz megállót").font(.subheadline.weight(.semibold))
                if family != .accessoryRectangular {
                    Text("Tartsd nyomva a widgetet, és a szerkesztésnél add meg.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
        }
    }

    private func next(_ board: StopEntry.Board) -> StopArrival? { board.upcoming(entry.now).first }

    /// Shares its one line with the date: the line and the minutes are all that fits, not even an icon.
    private func inline(_ board: StopEntry.Board) -> some View {
        Text(next(board).map { "\($0.routeShortName) · \(inlineTime($0, board))" } ?? board.shortEmptyText(entry.now))
    }

    /// "7 perc", or the clock time from an hour on and once the data is old, as on the other widgets.
    private func inlineTime(_ arrival: StopArrival, _ board: StopEntry.Board) -> String {
        guard board.isFresh(entry.now), Wording.minutes(from: entry.now, to: arrival.effectiveArrival) < 60 else { return Budapest.clock(arrival.effectiveArrival) }
        return Wording.departure(arrival.effectiveArrival, now: entry.now, live: arrival.hasPrediction, short: true)
    }

    private func circular(_ board: StopEntry.Board) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            if let next = next(board) {
                VStack(spacing: 0) {
                    Text(next.routeShortName).font(.system(.headline, weight: .heavy)).minimumScaleFactor(0.6)
                    Text(Budapest.clock(next.effectiveArrival)).font(.caption2).monospacedDigit()
                }
                .lineLimit(1)
            } else {
                Image(systemName: "bus.fill")
            }
        }
    }

    private func rectangular(_ board: StopEntry.Board) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(board.stop.title).font(.headline).lineLimit(1).widgetAccentable()
            ForEach(board.upcoming(entry.now).prefix(2), id: \.rowId) { arrival in
                HStack(spacing: 4) {
                    Text(arrival.routeShortName).fontWeight(.heavy)
                    Text(arrival.headsign.headsignEnd).lineLimit(1)
                    Spacer(minLength: 2)
                    LiveMark(live: arrival.hasPrediction)
                    if board.isFresh(entry.now) {
                        MinutesLabel(arrival.effectiveArrival, now: entry.now, live: arrival.hasPrediction, font: .caption)
                    } else {
                        OldTime(arrival: arrival, now: entry.now)
                    }
                }
                .font(.caption)
            }
            if board.upcoming(entry.now).isEmpty { Text(board.emptyText(entry.now)).font(.caption) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension TransitStop {
    var title: String { customName ?? name }
}

extension StopEntry.Board {
    /// Departures that have all left since say nothing about what comes next.
    private func isEmpty(_ now: Date) -> Bool { departures.map { $0.arrivals.isEmpty || $0.isFresh(now) } ?? false }

    func emptyText(_ now: Date) -> String {
        guard departures != nil else { return "Nem sikerült frissíteni" }
        return isEmpty(now) ? "Most nem indul járat" : "Nincs friss adat"
    }

    func shortEmptyText(_ now: Date) -> String { isEmpty(now) ? "Nincs indulás" : "Nincs friss adat" }

    func upcoming(_ now: Date) -> [StopArrival] { departures?.upcoming(now) ?? [] }
    func isFresh(_ now: Date) -> Bool { departures?.isFresh(now) ?? false }
}

/// A clock time, with the day where it is not today's.
struct OldTime: View {
    let arrival: StopArrival
    let now: Date

    var body: some View {
        HStack(spacing: 4) {
            if let day = ScheduledTiming(departure: arrival.effectiveArrival, now: now).otherDay {
                Text(day).font(.caption2).foregroundStyle(.secondary)
            }
            Text(Budapest.clock(arrival.effectiveArrival)).monospacedDigit()
        }
        .lineLimit(1)
    }
}

/// Up to three stops under each other, which share the room for `rows` departures.
struct StopBoards: View {
    let entry: StopEntry
    let rows: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(entry.boards, id: \.stop.id) { board in
                Link(destination: AppURL.stop(board.stop)) {
                    // Every title takes the place of a departure.
                    StopBoard(board: board, now: entry.now, rows: (rows + 1) / entry.boards.count - 1, isWide: true)
                }
            }
        }
    }
}

private struct StopBoard: View {
    let board: StopEntry.Board
    let now: Date
    let rows: Int
    let isWide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(board.stop.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).widgetAccentable()
                Spacer(minLength: 0)
                Button(intent: RefreshIntent()) { Image(systemName: "arrow.clockwise").font(.caption.weight(.semibold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Frissítés")
            }
            ForEach(board.upcoming(now).prefix(rows), id: \.rowId) { arrival in
                HStack(spacing: 7) {
                    RouteBadge(arrival.routeShortName, color: arrival.routeColor, size: .small)
                    if isWide { Text(arrival.headsign.headsignEnd).font(.caption).lineLimit(1) }
                    Spacer(minLength: 0)
                    if board.isFresh(now) {
                        LiveTime(arrival.effectiveArrival, now: now, live: arrival.hasPrediction, font: .subheadline, tint: arrival.status.color)
                    } else {
                        HStack(spacing: 5) {
                            LiveMark(live: false)
                            OldTime(arrival: arrival, now: now).font(.subheadline.weight(.semibold))
                        }
                    }
                }
            }
            if board.upcoming(now).isEmpty { Text(board.emptyText(now)).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
    }
}

extension StopEntry {
    /// For the widget gallery.
    static var sample: StopEntry {
        let now = Date()
        let lines = [("7E", "009FE3", "Újpalota, Nyírpalota út", 3), ("4", "FFD800", "Széll Kálmán tér M", 6), ("M2", "E41F18", "Déli pályaudvar", 8), ("907", "1E1E1E", "Örs vezér tere M+H", 14)]
        let arrivals = lines.enumerated().map { index, line in
            StopArrival(tripId: "sample\(index)", routeShortName: line.0, routeColor: line.1, headsign: line.2, live: now.addingTimeInterval(Double(line.3) * 60 + 20))
        }
        return StopEntry(date: now, boards: [Board(stop: TransitStop(id: "sample", name: "Blaha Lujza tér M", lat: 0, lon: 0), departures: Departures(arrivals: arrivals, fetchedAt: now))])
    }
}
