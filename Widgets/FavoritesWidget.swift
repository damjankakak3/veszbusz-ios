import SwiftUI
import VeszBuszCore
import VeszBuszShared
import WidgetKit

/// All the favourites at a glance, each with what leaves next.
struct FavoritesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "favorites", provider: FavoritesProvider()) { entry in
            FavoritesWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Kedvencek")
        .description("Az összes kedvenc megálló a következő járatokkal.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct FavoritesProvider: TimelineProvider {
    func placeholder(in context: Context) -> StopEntry { .favorites(context.family.favoriteRows) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (StopEntry) -> Void) {
        let rows = context.family.favoriteRows
        if context.isPreview { return completion(.favorites(rows)) }
        Task { completion(StopEntry(date: Date(), boards: await WidgetData.boards(SharedContainer.favorites.prefix(rows)))) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<StopEntry>) -> Void) {
        let rows = context.family.favoriteRows
        Task {
            let boards = await WidgetData.boards(SharedContainer.favorites.prefix(rows))
            // The control asks for its departure only when it is told to.
            ControlCenter.shared.reloadControls(ofKind: "next")
            completion(StopEntry.timeline(boards))
        }
    }
}

private extension WidgetFamily {
    var favoriteRows: Int { self == .systemLarge ? 7 : 3 }
}

private struct FavoritesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StopEntry

    var body: some View {
        if entry.boards.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "star").font(.title2).foregroundStyle(Color.brand)
                // Some sideloading tools cut the widgets off from the app.
                let isCutOff = SharedContainer.store == nil
                Text(isCutOff ? "A kedvencek itt nem érhetők el" : "Még nincs kedvenc").font(.subheadline.weight(.semibold))
                Text(isCutOff ? "Az „Indulások” widgetben is lehet megállót választani." : "A megálló oldalán, a csillaggal lehet hozzáadni.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        } else if entry.boards.count <= (family == .systemLarge ? 3 : 1) {
            // A few of them leave room for more departures, and for where those go.
            StopBoards(entry: entry, rows: family == .systemLarge ? 9 : 4)
        } else {
            VStack(spacing: 0) {
                ForEach(entry.boards, id: \.stop.id) { board in
                    if board.stop.id != entry.boards.first?.stop.id { Divider() }
                    Link(destination: AppURL.stop(board.stop)) {
                        FavoriteBoard(board: board, now: entry.now)
                    }
                        .frame(maxHeight: 54)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// One stop on one line: where it is and the next three departures.
private struct FavoriteBoard: View {
    let board: StopEntry.Board
    let now: Date

    var body: some View {
        let next = Array(board.upcoming(now).prefix(3))
        HStack(spacing: 6) {
            Text(board.stop.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).widgetAccentable()
                .frame(maxWidth: .infinity, alignment: .leading)
            if next.isEmpty { Text(board.emptyText(now)).font(.caption).foregroundStyle(.secondary) }
            ForEach(next, id: \.rowId) { arrival in
                VStack(spacing: 2) {
                    RouteBadge(arrival.routeShortName, color: arrival.routeColor, size: .small)
                    time(arrival).font(.caption2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(width: 46)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }

    /// Minutes only for what is live; the timetable, and an old answer, get a clock time.
    private func time(_ arrival: StopArrival) -> Text {
        let minutes = Wording.minutes(from: now, to: arrival.effectiveArrival)
        guard board.isFresh(now), arrival.hasPrediction, minutes < 60 else {
            return Text(Budapest.clock(arrival.effectiveArrival)).foregroundStyle(.secondary)
        }
        return Text(Wording.leadShort(minutes)).foregroundStyle(arrival.status.color)
    }
}

private extension StopEntry {
    /// For the widget gallery.
    static func favorites(_ rows: Int) -> StopEntry {
        let now = Date()
        let stops: [(String, [(String, String, String, Double)])] = [
            ("Blaha Lujza tér M", [("7E", "009FE3", "Újpalota", 3), ("4", "FFD800", "Széll Kálmán tér M", 4), ("907", "1E1E1E", "Újpalota", 9)]),
            ("Otthon", [("133E", "009FE3", "Nagytétény", 6), ("7", "009FE3", "Albertfalva", 11)]),
            ("Kálvin tér M", [("47", "FFD800", "Deák Ferenc tér M", 2), ("49", "FFD800", "Deák Ferenc tér M", 7), ("M3", "005CA5", "Kőbánya-Kispest M", 8)]),
            ("Örs vezér tere M+H", [("M2", "E41F18", "Déli pályaudvar M", 5), ("H8", "EC638A", "Gödöllő", 12)]),
            ("Széll Kálmán tér M", [("6", "FFD800", "Móricz Zsigmond körtér M", 1), ("59", "FFD800", "Farkasréti temető", 10)]),
        ]
        let boards = stops.prefix(rows).enumerated().map { index, stop in
            Board(
                stop: TransitStop(id: "sample\(index)", name: stop.0, lat: 0, lon: 0),
                departures: Departures(arrivals: stop.1.map { line in
                    StopArrival(tripId: "sample\(index)\(line.0)", routeShortName: line.0, routeColor: line.1, headsign: line.2, live: now.addingTimeInterval(line.3 * 60 + 20))
                }, fetchedAt: now)
            )
        }
        return StopEntry(date: now, boards: boards)
    }
}
