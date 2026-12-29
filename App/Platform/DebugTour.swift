#if DEBUG
import UIKit
import VeszBuszCore

/// Opens one screen straight from the launch environment, for pictures on
/// systems UI tests cannot drive: SIMCTL_CHILD_SCREEN=trip xcrun simctl launch …
enum DebugTour {
    @MainActor
    static func run(_ app: AppModel) async {
        guard let screen = ProcessInfo.processInfo.environment["SCREEN"], !screen.isEmpty else { return }
        switch screen {
        case "planner": app.push(.planner)
        case "nearby": app.push(.nearby)
        case "settings": app.present(.settings)
        case "routines": app.tab = .routines
        case "samples", "sampleslong": await samples(app, long: screen == "sampleslong")
        case "find": app.tab = .ride
        case "search": app.tab = .search
        case "trains":
            app.tab = .ride
            app.push(.trains(query: ""))
        case "train", "riding", "driving", "mini", "followed": await train(app, screen)
        case "viewer": app.sheet = .viewer(token: "sample")
        case "group", "groupfar": app.sheet = .group(token: screen)
        case "rural", "ruraltrip":
            // Timetable only, and at night nothing before the morning.
            let found = (try? await app.core.backend.searchRegionalStops("Eger")) ?? []
            guard let stop = found.first.map(TransitStop.init) else { return print("tour: no rural stops") }
            try? await app.core.database.addFavorite(stop)
            app.push(.stop(stop))
            guard screen == "ruraltrip", let next = try? await app.core.stops.board(stop.id).arrivals.first else { return }
            app.push(.regionalTrip(RegionalTripReference(
                tripId: next.tripId, route: next.routeShortName, headsign: next.headsign, boardingSeconds: next.departureSeconds, boarding: next.scheduledArrival
            )))
        case "square", "squaretrip":
            // Deák Ferenc tér as a whole, with all its platforms.
            guard let stop = await app.core.stops.stop("BKK_CS011732") else { return print("tour: no such stop") }
            app.push(.stop(stop))
            guard screen == "squaretrip", let next = try? await app.core.stops.board(stop.id).arrivals.first(where: { $0.hasPrediction && $0.stopSequence > 2 }) else { return }
            app.push(.trip(TripReference(tripId: next.tripId, route: next.routeShortName, color: next.routeColor, headsign: next.headsign, stopId: next.stopId ?? stop.id)))
        case "asked", "askedtrip":
            // The 157 serves the end of its way only when asked.
            guard let stop = await app.core.stops.stop("BKK_F00339") else { return print("tour: no such stop") }
            app.push(.stop(stop))
            guard screen == "askedtrip", let next = try? await app.core.stops.board(stop.id).arrivals.first(where: { $0.onRequest == true }) else { return }
            app.push(.trip(TripReference(tripId: next.tripId, route: next.routeShortName, color: next.routeColor, headsign: next.headsign, stopId: stop.id)))
        // Both sides of one road, a stop with its own name, and one outside Budapest.
        case "favorites":
            let blaha = ((try? await app.core.stops.search("Blaha Lujza tér M")) ?? []).filter { $0.routeShortNames.contains("4") }
            for stop in blaha.prefix(2) { try? await app.core.database.addFavorite(stop) }
            if let work = (try? await app.core.stops.search("Deák Ferenc tér"))?.first(where: { $0.routeShortNames.contains("47") }) {
                try? await app.core.database.addFavorite(work)
                await app.edit { try await $0.renameFavorite(work.id, to: "Munka") }
            }
            if let square = (try? await app.core.stops.search("Kálvin tér"))?.first(where: { $0.routeShortNames.contains("47") }) {
                try? await app.core.database.addFavorite(square)
            }
            if let far = (try? await app.core.backend.searchRegionalStops("Eger"))?.first.map(TransitStop.init) {
                try? await app.core.database.addFavorite(far)
            }
        case "alerted":
            // A stop where the first line with a service alert has a live vehicle, whatever the hour.
            for name in ["Astoria", "Blaha Lujza tér M", "Keleti pályaudvar", "Szent Imre Kórház", "Móricz Zsigmond körtér", "Széll Kálmán tér"] {
                for stop in ((try? await app.core.stops.search(name)) ?? []).prefix(8) {
                    guard let board = try? await app.core.stops.board(stop.id), board.upcoming(.now).first(where: \.hasAlerts)?.hasPrediction == true else { continue }
                    return app.push(.stop(stop))
                }
            }
        default: await departures(app, screen)
        }
    }

    /// Three made-up routines with real lines, each with several ways to go: what the list is for.
    @MainActor
    private static func samples(_ app: AppModel, long: Bool) async {
        func stop(_ id: String, _ name: String, _ lat: Double, _ lon: Double) -> PresetStopRef { PresetStopRef(stopId: "BKK_\(id)", name: name, lat: lat, lon: lon) }
        func line(_ name: String, _ id: String, _ color: String) -> PresetRouteRef { PresetRouteRef(shortName: name, routeId: "BKK_\(id)", color: color) }
        let tram = "FFD800", bus = "009EE3"
        let m1 = line("M1", "5100", "FFD800"), m2 = line("M2", "5200", "E41F18"), m3 = line("M3", "5300", "005CA5"), m4 = line("M4", "5400", "4CA22F")
        let t4 = line("4", "3040", tram), t6 = line("6", "3060", tram), t47 = line("47", "3470", tram), t49 = line("49", "3490", tram)
        let t56 = line("56", "3560", tram), t56A = line("56A", "3561", tram), t61 = line("61", "3610", tram)

        let szell = stop("CS070997", "Széll Kálmán tér M", 47.5070, 19.0252), gellert = stop("008590", "Szent Gellért tér - Műegyetem M", 47.4833, 19.0531)
        let oktogon = stop("CSF01082", "Oktogon M", 47.5053, 19.0629), airport = stop("F04599", "Liszt Ferenc Airport 2", 47.4325, 19.2612)
        let moricz = stop("CSF02198", "Móricz Zsigmond körtér M", 47.4773, 19.0478)
        var routines: [(String, [[RideDraft]])] = [
            ("Egyetem", [
                [RideDraft(board: szell, routes: [t56, t56A], alight: gellert)],
                [RideDraft(board: szell, routes: [m2], alight: stop("F01019", "Astoria", 47.4948, 19.0625)),
                 RideDraft(board: stop("F01012", "Astoria M", 47.4946, 19.0597), routes: [t47, t49], alight: gellert)],
                [RideDraft(board: szell, routes: [m2], alight: stop("F01336", "Keleti pályaudvar", 47.4997, 19.0829)),
                 RideDraft(board: stop("056233", "Keleti pályaudvar", 47.5001, 19.0807), routes: [m4], alight: stop("056223", "Szent Gellért tér - Műegyetem", 47.4826, 19.0540))],
            ]),
            ("Reptér", [
                [RideDraft(board: oktogon, routes: [m1], alight: stop("F00962", "Deák Ferenc tér", 47.4975, 19.0547)),
                 RideDraft(board: stop("F00950", "Deák Ferenc tér M", 47.4969, 19.0557), routes: [line("100E", "1005", bus)], alight: airport)],
                [RideDraft(board: oktogon, routes: [t4, t6], alight: stop("F01194", "Corvin-negyed M", 47.4862, 19.0701)),
                 RideDraft(board: stop("F01189", "Corvin-negyed", 47.4849, 19.0722), routes: [m3], alight: stop("F01544", "Kőbánya-Kispest", 47.4634, 19.1488)),
                 RideDraft(board: stop("038675", "Kőbánya-Kispest M", 47.4632, 19.1473), routes: [line("200E", "2005", bus)], alight: airport)],
            ]),
            ("Kirándulás", [
                [RideDraft(board: moricz, routes: [t61], alight: stop("F02460", "Széll Kálmán tér M", 47.5069, 19.0242)),
                 RideDraft(board: stop("F02473", "Széll Kálmán tér M", 47.5066, 19.0239), routes: [line("21", "0210", bus)], alight: stop("F02449", "Normafa, Gyermekvasút", 47.5004, 18.9707))],
                [RideDraft(board: moricz, routes: [t56, t56A, t61], alight: stop("007975", "Hűvösvölgy", 47.5432, 18.9643))],
                [RideDraft(board: moricz, routes: [t6], alight: stop("F00192", "Margit híd, budai hídfő H", 47.5147, 19.0382)),
                 RideDraft(board: stop("09019190", "Margit híd, budai hídfő", 47.5154, 19.0394), routes: [line("H5", "H5", "8A236C")], alight: stop("09142221", "Szentendre", 47.6610, 19.0756))],
            ]),
        ]
        if long {
            // More changes and more lines than anybody should need: does it still fit?
            func way(_ rides: [[PresetRouteRef]]) -> [RideDraft] {
                rides.enumerated().map { index, lines in
                    RideDraft(
                        board: index == 0 ? moricz : stop("P\(index)", "Átszállás \(index)", 47.5, 19.05), routes: lines,
                        alight: index == rides.count - 1 ? airport : stop("P\(index + 1)", "Átszállás \(index + 1)", 47.5, 19.05)
                    )
                }
            }
            let buses = ["7", "8E", "107", "108E", "110", "112", "133E", "178", "907"].map { line($0, "X\($0)", bus) }
            routines.insert(("Át a városon, minden lehetséges módon", [
                way([[t61], [m2], [m3], [line("99", "X99", bus)], [line("3", "X3", tram)], [line("85", "X85", bus)]]),
                way([[t56, t56A], buses, [m3, line("923", "X923", "1E1E1E")], [line("85", "X85", bus), line("85E", "X85E", bus)]]),
                way([[t47, t49, m4], buses]), way([buses]), way([[t6], [m2]]),
            ]), at: 0)
        }
        var ids: [String] = []
        for (name, ways) in routines {
            var draft = RoutineDraft()
            draft.id = "sample-\(ids.count)"
            draft.name = name
            for way in ways {
                draft.setStart(way[0].board)
                draft.addWay(after: Array(way.dropLast()), way[way.count - 1])
            }
            guard let preset = draft.preset else { print("tour: \(name): \(draft.problem ?? "")"); continue }
            do { try await app.core.database.save(preset) } catch { print("tour: \(error)") }
            ids.append(preset.id)
        }
        try? await app.core.database.reorderPresets(ids)
        app.tab = .routines
    }

    /// Four riders who never were: starting a real group for a picture would write to the server.
    static func group(_ token: String) -> PublicGroupView? {
        guard ProcessInfo.processInfo.environment["SCREEN"] == token else { return nil }
        let now = Date(), far = token == "groupfar"
        func rider(_ name: String, _ line: String, _ color: String, _ passed: Int, _ start: String, _ end: String, late: Int = 0, arrived: Bool = false) -> [String: Any] {
            var stops = [start, "Astoria M", "Uránia", "Blaha Lujza tér M", "Keleti pályaudvar M", "Zugló vasútállomás", end]
            if passed > 4 { stops.remove(at: 1) }
            func time(_ index: Int, _ delay: Int) -> String { now.addingTimeInterval(Double((index - passed) * 180 + delay * 60 + 40)).isoString }
            let rows = stops.enumerated().map { index, stop in
                ["name": stop, "scheduled": time(index, 0), "predicted": time(index, late),
                 "state": index == stops.count - 1 ? "destination" : index == passed ? "current" : index < passed ? "passed" : "upcoming"]
            }
            let eta = time(stops.count - 1, late)
            let leg: [String: Any] = [
                "route": ["short": line, "color": color, "type": "BUS"], "headsign": end, "board": start, "alight": end, "status": "current",
                "departure": time(0, 0), "arrival": eta, "delaySec": late * 60, "stops": rows, "currentStopIndex": passed,
            ]
            let snapshot: [String: Any] = [
                "v": 1, "kind": "single", "updatedAt": now.isoString, "live": true, "phase": arrived ? "arrived" : "riding",
                "final": ["stopName": end, "eta": eta, "delaySec": late * 60], "legs": [leg],
            ]
            var share: [String: Any] = ["status": arrived ? "arrived" : "active", "updatedAt": now.epochMs, "snapshot": snapshot]
            if arrived { share["endedAt"] = now.epochMs - 120_000 }
            return ["token": "sample-\(name)", "name": name, "owner": name == "Anna", "share": share]
        }
        let end = "Újpalota, Nyírpalota út"
        let members = [
            rider("Anna", "7E", "009FE3", 5, "Ferenciek tere M", end, late: 2), rider("Bence", "8E", "009FE3", 3, "Kálvin tér M", end),
            rider("Andi", "M2", "E41F18", 1, "Deák Ferenc tér", far ? "Örs vezér tere M+H" : end, late: 6),
            rider("Dóri", "133E", "009FE3", 6, "Keleti pályaudvar M", end, arrived: true),
        ] + (far ? [["token": "sample-Emma", "name": "Emma", "share": ["status": "active"]]] : [])
        let view: [String: Any] = ["status": "active", "members": members, "serverTime": now.epochMs]
        do { return try JSONDecoder().decode(PublicGroupView.self, from: JSONSerialization.data(withJSONObject: view)) } catch {
            print("tour: \(error)")
            return nil
        }
    }

    static func share(_ token: String) -> PublicShareView? {
        token == "sample" ? group("viewer")?.members?.first?.share : nil
    }

    @MainActor
    private static func train(_ app: AppModel, _ screen: String) async {
        let trains = (try? await app.core.trains.activeTrains()) ?? []
        // A long trip, so that it does not arrive while being looked at.
        let far = trains.first { train in ["Szeged", "Debrecen", "Miskolc", "Pécs"].contains { train.vehicle.headsign.contains($0) } }
        guard let train = far ?? trains.first else { return print("tour: no trains") }
        app.tab = .ride
        if screen == "train" { return app.push(.train(train)) }
        do { _ = try await app.core.follow(train.vehicle) } catch { print("tour: \(error)") }
        app.showsRide = screen == "riding" || screen == "driving"
        // The way ahead, for `simctl location start`: the phone can then be moved along with the train.
        if screen == "driving", let journey = app.core.ride.journey, let geometry = RouteGeometry.of(journey), let meters = geometry.vehicleMeters(journey) {
            let way = stride(from: meters, to: min(meters + 4_000, geometry.line.lengthMeters), by: 100).map(geometry.line.point(at:))
            print("way:", way.map { "\($0.lat),\($0.lon)" }.joined(separator: " "))
            fflush(stdout)
        }
        if screen == "followed" { app.push(.trains(query: "")) }
        if ProcessInfo.processInfo.environment["TURN"] != nil { await turn() }
    }

    /// Turns the page every four seconds, to every side and also right over.
    @MainActor
    private static func turn() async {
        try? await Task.sleep(for: .seconds(8))
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        for (name, way) in [("right", UIInterfaceOrientationMask.landscapeRight), ("up", .portrait), ("left", .landscapeLeft), ("over", .landscapeRight), ("up", .portrait)] {
            print("turn: \(name) \(Date().timeIntervalSince1970)")
            fflush(stdout)
            scene?.requestGeometryUpdate(.iOS(interfaceOrientations: way))
            try? await Task.sleep(for: .seconds(4))
        }
    }

    @MainActor
    private static func departures(_ app: AppModel, _ screen: String) async {
        let core = app.core
        let found = (try? await core.stops.search("Blaha Lujza tér M")) ?? []
        let boards = await withTaskGroup(of: (TransitStop, StopArrival)?.self) { group in
            for stop in found.prefix(8) {
                group.addTask {
                    // With NET=off there is only what was saved.
                    var board = try? await core.stops.board(stop.id)
                    if board == nil { board = await core.stops.cachedBoard(stop.id) }
                    guard let next = board?.arrivals.first(where: \.hasPrediction) else { return nil }
                    return (stop, next)
                }
            }
            var all: [(TransitStop, StopArrival)] = []
            for await one in group { if let one { all.append(one) } }
            return all
        }
        guard let (stop, next) = boards.first else { return print("tour: nothing leaves, \(found.count) stops") }
        switch screen {
        case "stop": app.push(.stop(stop))
        case "trip":
            app.push(.trip(TripReference(tripId: next.tripId, route: next.routeShortName, color: next.routeColor, headsign: next.headsign, stopId: stop.id)))
        case "line": app.push(.line(TransitRoute(id: next.routeId, shortName: next.routeShortName, color: next.routeColor)))
        default: try? await core.database.addFavorite(stop)
        }
    }
}
#endif
