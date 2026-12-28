import Foundation
import Testing
@testable import VeszBuszCore

private let now = Date(epoch: 1_790_000_000)

@Suite struct WordingTests {
    @Test func aPassedTimetableDepartureMayBeLate() {
        #expect(Wording.departure(now.addingTimeInterval(-40), now: now, live: false) == "késhet")
        #expect(Wording.departure(now.addingTimeInterval(-40), now: now, live: true) == "most")
        #expect(Wording.departure(now.addingTimeInterval(-300), now: now, live: true) == "elindult")
        #expect(Wording.departure(now.addingTimeInterval(-300), now: now, live: false) == "késhet")
        #expect(Wording.departure(now.addingTimeInterval(-960), now: now, live: false) == "elindult")
        #expect(Wording.departure(now.addingTimeInterval(7 * 60), now: now, live: true) == "7 perc múlva")
        #expect(Wording.departure(now.addingTimeInterval(7 * 60), now: now, live: true, short: true) == "7 perc")
        #expect(Wording.departure(now.addingTimeInterval(75 * 60), now: now, live: true) == "1 óra 15 perc múlva")
    }

    @Test func hintSaysWhenToSetOff() {
        func hint(_ start: Double, _ boarding: Double? = nil) -> DepartureHint {
            DepartureHint(start: now.addingTimeInterval(start), now: now, boarding: boarding.map(now.addingTimeInterval))
        }
        #expect(hint(-61) == .gone)
        #expect(hint(-61, 185) == .boarding(3))
        #expect(hint(-300, -61) == .gone)
        #expect(hint(-60) == .now)
        #expect(hint(59) == .now)
        #expect(hint(250) == .inMinutes(4))
        #expect(hint(3_600) == .later)
    }
}

@Suite struct RoutineDraftTests {
    private func ref(_ id: String) -> PresetStopRef { PresetStopRef(stopId: id, name: "Megálló \(id)", lat: 47.5, lon: 19) }
    private func ride(_ from: String, _ to: String?, _ routes: String...) -> RideDraft {
        RideDraft(board: ref(from), routes: routes.map { PresetRouteRef(shortName: $0) }, alight: to.map(ref))
    }

    private func draft(_ ways: [RideDraft]...) -> RoutineDraft {
        var draft = RoutineDraft()
        draft.name = "Haza"
        draft.setStart(ref("A"))
        for way in ways {
            draft.addWay(after: Array(way.dropLast()), way[way.count - 1])
        }
        return draft
    }

    @Test func savesAsATreeAndComesBack() throws {
        let draft = draft([ride("A", "B", "1"), ride("B", "C", "2")], [ride("A", "B", "1"), ride("B", "D", "3")])
        let preset = try #require(draft.preset)
        #expect(preset.legs.count == 1)
        #expect(preset.legs[0].next.count == 2)
        let again = RoutineDraft(preset)
        #expect(again.id == preset.id)
        #expect(again.ways.map { $0.destination?.stopId } == ["C", "D"])
        #expect(again.preset?.legs.count == 1)
    }

    @Test func aNewStartKeepsTheRestButAsksForACheck() {
        var draft = draft([ride("A", "B", "1"), ride("B", "C", "2")])
        draft.setStart(ref("X"))
        #expect(draft.ways[0].rides[0].board.stopId == "X")
        #expect(draft.ways[0].rides[0].alightNeedsCheck)
        #expect(!draft.ways[0].rides[1].alightNeedsCheck)
        draft.markChecked(draft.ways[0].rides[0])
        #expect(!draft.ways[0].rides[0].alightNeedsCheck)
    }

    @Test func theNextRideFollowsAMovedAlight() {
        var draft = draft([ride("A", "B", "1"), ride("B", "C", "2")])
        var first = draft.ways[0].rides[0]
        first.alight = ref("B2")
        draft.replace(first, in: draft.ways[0].id)
        #expect(draft.ways[0].rides[1].board.stopId == "B2")
        // A walk between the two stays as it was.
        var second = draft.ways[0].rides[1]
        second.board = ref("W")
        draft.replace(second, in: draft.ways[0].id)
        first.alight = ref("B3")
        draft.replace(first, in: draft.ways[0].id)
        #expect(draft.ways[0].rides[1].board.stopId == "W")
    }

    @Test func removingAndInsertingKeepTheChain() {
        var draft = draft([ride("A", "B", "1"), ride("B", "C", "2")])
        let way = draft.ways[0].id
        draft.insert(ride("B", "M", "9"), before: draft.ways[0].rides[1].id, in: way)
        #expect(draft.ways[0].rides.map(\.board.stopId) == ["A", "B", "M"])
        draft.removeRide(draft.ways[0].rides[1].id, from: way)
        #expect(draft.ways[0].rides.map(\.board.stopId) == ["A", "B"])
        draft.removeRide(draft.ways[0].rides[1].id, from: way)
        draft.removeRide(draft.ways[0].rides[0].id, from: way)
        #expect(draft.ways.isEmpty)
    }

    @Test func forksAreOfferedOncePerPlace() {
        let draft = draft([ride("A", "B", "1"), ride("B", "C", "2")], [ride("A", "B", "1"), ride("B", "D", "3")])
        #expect(draft.forkPoints.map(\.stop.stopId) == ["A", "B"])
    }

    @Test func saysWhatIsMissing() {
        var draft = RoutineDraft()
        #expect(draft.problem == "Adj nevet a rutinnak.")
        draft.name = "Haza"
        #expect(draft.problem == "Válassz indulási megállót.")
        draft.setStart(ref("A"))
        #expect(draft.problem == "Add hozzá az első járatot.")
        draft.addWay(after: [], ride("A", nil, "1"))
        #expect(draft.problem == "Egy szakaszhoz nincs leszállás kiválasztva.")
        let twins = self.draft([ride("A", "B", "1")], [ride("A", "B", "1")])
        #expect(twins.problem == "2. út: Ugyanaz, mint az 1. út. Módosítsd, vagy töröld.")
        let prefix = self.draft([ride("A", "B", "1")], [ride("A", "B", "1"), ride("B", "C", "2")])
        #expect(prefix.problem == "1. út: Ez a 2. út eleje. Egészítsd ki, vagy töröld.")
    }

    @Test func numbersGetTheirArticle() {
        #expect([1, 5, 50, 53, 1_000, 1_500].allSatisfy { Wording.article($0) == "az" })
        #expect([2, 3, 4, 6, 10, 11, 15, 19, 100, 120].allSatisfy { Wording.article($0) == "a" })
    }

    @Test func alightsAreGroupedByDirection() {
        let runs = [
            AlightSection.Run(route: "1", headsign: "Észak ", stops: ["A", "B", "C"].map(ref)),
            AlightSection.Run(route: "2", headsign: "Észak", stops: ["A", "C"].map(ref)),
            AlightSection.Run(route: "1", headsign: "Dél", stops: ["C", "A"].map(ref)),
        ].map { run in
            var run = run
            run.stops = run.stops.enumerated().map { index, stop in
                var stop = stop
                stop.lat += Double(stop.stopId.unicodeScalars.first!.value) * 0.01
                return stop
            }
            return run
        }
        let sections = AlightSection.build(runs[0].stops[0], runs)
        #expect(sections.map(\.title) == ["Észak"])
        #expect(sections[0].options.map(\.stop.stopId) == ["B", "C"])
        #expect(sections[0].options.map(\.servedByAll) == [false, true])
    }

    /// 7E leaves its terminus and calls round the corner, at a stop of the same name.
    @Test func nobodyAlightsWhereTheyBoard() {
        func stop(_ id: String, _ name: String, _ lat: Double, _ lon: Double) -> PresetStopRef {
            PresetStopRef(stopId: id, name: name, lat: lat, lon: lon)
        }
        let terminus = stop("BKK_008782", "Blaha Lujza tér M", 47.49684, 19.06907)
        let corner = stop("BKK_F01164", "Blaha Lujza tér M", 47.49669, 19.06953)
        let next = stop("BKK_F01159", "Keleti pályaudvar M", 47.50047, 19.08196)
        // A loop ends where it began: that is somewhere to go.
        for (stops, expected) in [([terminus, corner, next], ["BKK_F01159"]), ([terminus, corner, next, terminus], ["BKK_F01159", "BKK_008782"])] {
            for board in [terminus, corner] {
                let sections = AlightSection.build(board, [AlightSection.Run(route: "7E", headsign: "Újpalota", stops: stops)])
                #expect(sections.first?.options.map(\.stop.stopId) == expected)
            }
        }
    }
}

@Suite struct TravelStatisticsTests {
    @Test func addsUpTheYear() async throws {
        let database = try Database(path: nil)
        let day = 86_400_000
        let rides = [(1, "107", 4_000), (2, "M2", 10_000), (20, "107", nil), (200, "107", 6_000), (400, "107", 9_000)] as [(Int, String, Int?)]
        for (ago, route, meters) in rides {
            _ = try await database.addHistory(TripHistoryRow(
                type: "BOARDED", routeShortName: route, stopId: "s", stopName: "S", timestamp: now.epochMs - ago * day, distanceMeters: meters
            ))
        }
        let stats = try await database.statistics(now: now)
        #expect((stats.trips, stats.week, stats.month, stats.year) == (5, 2, 3, 4))
        #expect(stats.kilometers == 26) // the unmeasured one counts as the median, 6 km
        #expect(stats.savedCO2Kg == 3)
        #expect(stats.topRoutes.first == NamedCount(name: "107", count: 4))
        #expect(stats.rhythm == nil)
    }

    @Test func platformsOfOnePlaceCountTogether() async throws {
        let database = try Database(path: nil)
        for (id, name) in [("a", "Blaha Lujza tér M"), ("b", "Blaha Lujza tér M"), ("b", "Blaha Lujza tér M"), ("c", "Örs vezér tere M+H")] {
            _ = try await database.addHistory(TripHistoryRow(type: "VIEWED", stopId: id, stopName: name, timestamp: now.epochMs))
        }
        #expect(try await database.topStops() == [NamedCount(name: "Blaha Lujza tér M", count: 3), NamedCount(name: "Örs vezér tere M+H", count: 1)])
    }

    @Test func rhythmFindsTheUsualTime() throws {
        // 2026-09-21 is a Monday.
        let monday = try #require(Date(iso: "2026-09-21T05:30:00Z"))
        let times = (0..<5).map { monday.epochMs + $0 * 7 * 86_400_000 } + [monday.epochMs + 86_400_000 + 3_600_000]
        let rhythm = try #require(TravelRhythm(times))
        #expect(rhythm.peakWeekday == 0)
        #expect(rhythm.peakHour == 7)
        #expect(rhythm.weekdays == [5, 1, 0, 0, 0, 0, 0])
    }

    @Test func familiarityCountsRidesNotTaps() {
        var journey = makeJourney("T1", route: TransitRoute(id: "r", shortName: "107"), stops: [(makeStop("a"), now)])
        journey.vehicle.licensePlate = "AAMH602"
        let hour = 3_600_000
        let rides = [
            VehicleRide(id: 1, tripId: "T1", timestamp: now.epochMs - 60_000),
            VehicleRide(id: 2, tripId: "T0", timestamp: now.epochMs - 24 * hour),
            VehicleRide(id: 3, tripId: "T0", timestamp: now.epochMs - 25 * hour),
        ]
        let found = VehicleFamiliarity(journey, rides: rides, now: now)
        #expect(found.previousRides == 1)
        #expect(found.summary(now: now) == "Ez már a 2. utazás ezzel a busszal (AAMH602), legutóbb tegnap")
        #expect(VehicleFamiliarity.day(now.addingTimeInterval(-40 * 86_400), now: now) == "aug. 12-én")
    }
}

@Suite struct RideFinderTests {
    private func fix(_ meters: Double = 0, accuracy: Double = 10, at seconds: Int = 0) -> Fix {
        Fix(lat: 47.5 + meters / 111_195, lon: 19, accuracyMeters: accuracy, timeMs: seconds * 1000, speedMps: nil)
    }

    private func stop(_ id: String, _ meters: Double) -> TransitStop { makeStop(id, 47.5 + meters / 111_195, 19) }

    @Test func oneCloseStopIsTheStop() {
        #expect(RideFinder.choose([stop("a", 8), stop("b", 45)], fix()) == .found(stop("a", 8)))
        #expect(RideFinder.choose([stop("a", 45)], fix()) == .found(stop("a", 45)))
        #expect(RideFinder.choose([stop("a", 30), stop("b", 45)], fix()) == .pick([stop("a", 30), stop("b", 45)]))
        let dense = [stop("a", 5), stop("b", 30), stop("c", 40)]
        #expect(RideFinder.choose(dense, fix()) == .pick(dense))
        // Indoors the phone may be streets away: never decide for the rider.
        #expect(RideFinder.choose([stop("a", 8)], fix(accuracy: 180)) == .pick([stop("a", 8)]))
    }

    @Test func headingNeedsMovement() {
        #expect(RideFinder.bearing([fix(0), fix(8, at: 4)]) == nil)
        #expect(abs((RideFinder.bearing([fix(0), fix(40, at: 4)]) ?? 90)) < 1)
        #expect(RideFinder.latest([fix(at: 1), fix(at: 3), fix(accuracy: 80, at: 9)])?.timeMs == 3_000)
    }

    @Test func metrosAreLeftOut() {
        func vehicle(_ route: String, _ type: RouteType = .bus) -> TrackedVehicle {
            TrackedVehicle(vehicleId: "v", tripId: "t", routeId: "BKK_\(route)", routeShortName: route, routeType: type, lat: 47, lon: 19)
        }
        #expect(!RideFinder.isTrackable(vehicle("M3", .metro)))
        #expect(!RideFinder.isTrackable(vehicle("M3")))
        #expect(RideFinder.isTrackable(vehicle("107")))
    }
}

@Suite struct TextTests {
    @Test func plusOfTheInterchangeComesBack() {
        #expect("Örs vezér tere M H".restoringPlus == "Örs vezér tere M+H")
        #expect("Örs vezér tere M H - Gödöllő".restoringPlus == "Örs vezér tere M+H - Gödöllő")
        #expect("Batthyány tér M HÉV".restoringPlus == "Batthyány tér M HÉV")
        #expect("Kossuth M Híd".restoringPlus == "Kossuth M Híd")
    }

    @Test func headsignSaysWhereItEnds() {
        #expect("Örs vezér tere M+H ► Gödöllő".headsignEnd == "Gödöllő")
        #expect("Örs vezér tere M+H ► Gödöllő".headsignVia == "Örs vezér tere M+H")
        #expect("Széll Kálmán tér M".headsignEnd == "Széll Kálmán tér M")
        // The last trams of the day; two spaces, as BKK writes it.
        #expect("KOCSISZÍNBE  Nagykőrösi út / Határ út".headsignEnd == "Nagykőrösi út / Határ út")
        #expect("KOCSISZÍNBE".headsignEnd == "KOCSISZÍNBE")
        #expect(rankedHeadings(["KOCSISZÍNBE  Bosnyák tér", "Mexikói út M", "Bosnyák tér"]) == ["Bosnyák tér", "Mexikói út M"])
        #expect("Széll Kálmán tér M".headsignVia == nil)
        #expect("".headsignEnd == "")
    }

    @Test func agesAndLeads() {
        #expect(Wording.age(seconds: -3) == "épp most")
        #expect(Wording.age(seconds: 45) == "45 másodperce")
        #expect(Wording.age(seconds: 185) == "3 perce")
        #expect(Wording.lead(75) == "1 óra 15 perc múlva")
        #expect(Wording.leadShort(75) == "1 ó 15 p")
        #expect("egyéb változás".startingWithCapital == "Egyéb változás")
        #expect("".startingWithCapital == "")
    }
}

@Suite struct DelayTests {
    /// The board, the ride, the vehicle list and the shared page all go through this one.
    @Test(arguments: [(0, 0), (29, 0), (30, 1), (89, 1), (90, 2), (150, 3), (210, 4), (-29, 0), (-60, -1), (-100, -2)])
    func aDelayIsTheSameEverywhere(seconds: Int, minutes: Int) {
        #expect(delayMinutes(seconds: seconds) == minutes)
        var arrival = StopArrival(tripId: "t", routeShortName: "7", routeColor: "", headsign: "", live: Date(epoch: 1_790_000_000))
        arrival.predictedArrival = arrival.scheduledArrival.addingTimeInterval(Double(seconds))
        #expect(arrival.delayMinutes == minutes)
    }
}
