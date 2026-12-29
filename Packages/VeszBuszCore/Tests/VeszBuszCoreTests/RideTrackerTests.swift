import Foundation
import Testing
@testable import VeszBuszCore

extension TimedTests {
@MainActor @Suite struct RideTrackerTests {
    private let time = VirtualClock()
    private let rides = FakeRides()
    private let platform = FakePlatform()

    private func tracker() throws -> RideTracker {
        RideTracker(rides: rides, database: try Database(path: ":memory:"), platform: platform, clock: time.clock)
    }

    /// Four stops a kilometre apart, a fresh vehicle at the first.
    private func journey(_ current: Int = 0) -> OnboardJourney {
        makeJourney(
            "trip", route: TransitRoute(id: "R", shortName: "7"),
            stops: (0..<4).map { (makeStop("S\($0)", 47.5 + Double($0) * 0.009), time.now.addingTimeInterval(Double($0) * 120)) },
            current: current, vehicle: vehicle(at: current)
        )
    }

    private func vehicle(at stop: Int) -> TrackedVehicle {
        TrackedVehicle(vehicleId: "bus", tripId: "trip", routeId: "R", lat: 47.5 + Double(stop) * 0.009, lon: 19, lastUpdate: time.now)
    }

    /// Every refresh finds the vehicle at `stop`.
    private func vehicleReaches(_ stop: Int) {
        let time = time
        rides.onRefresh = { journey in
            var copy = journey
            copy.currentStopIndex = stop
            copy.vehicle.lat = 47.5 + Double(stop) * 0.009
            copy.vehicle.lastUpdate = time.now
            return copy.settingDestination(journey.destinationStopIndex)
        }
    }

    @Test(arguments: [true, false]) func refreshKeepsADestinationPickedMeanwhile(immediate: Bool) async throws {
        let tracker = try tracker()
        let (asked, reply) = (Gate(), Gate())
        rides.onRefresh = { journey in
            await asked.open()
            await reply.wait()
            // A refreshed stop list may also gain an earlier call.
            var copy = journey
            var extra = journey.stops[0]
            extra.sequence = -1
            copy.stops.insert(extra, at: 0)
            copy.currentStopIndex = 2
            return copy
        }
        tracker.start(journey())
        tracker.setDestination(1)
        let refresh = immediate ? Task { await tracker.refreshNow() } : nil
        if !immediate { await time.advance(seconds: 8) }
        await asked.wait()
        tracker.setDestination(3)
        await reply.open()
        await refresh?.value
        await time.settle()
        #expect(tracker.journey?.currentStopIndex == 2)
        #expect(tracker.journey?.destinationStopIndex == 4)
        #expect(tracker.journey?.stops.last?.status == .destination)
        tracker.stop()
    }

    @Test func whereNobodyMayGetOffIsNoDestination() throws {
        let tracker = try tracker()
        var ride = journey()
        ride.stops[2].dropOffAllowed = false
        tracker.start(ride)
        tracker.setDestination(2)
        #expect(tracker.journey?.destinationStopIndex == nil)
        tracker.setDestination(3)
        #expect(tracker.journey?.destinationStopIndex == 3)
        tracker.stop()
    }

    @Test func aDestinationCanBeTakenBack() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        tracker.clearDestination()
        #expect(tracker.journey?.destinationStopIndex == nil)
        #expect(tracker.journey?.stops[3].status == .upcoming)
        vehicleReaches(2)
        await time.advance(seconds: 24)
        #expect(tracker.journey?.destinationStopIndex == nil)
        #expect(platform.alerts.isEmpty)
        tracker.stop()
    }

    @Test func warnsOnceBeforeTheDestinationAndArrivesAfterTwoLooks() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        vehicleReaches(0)
        await time.advance(seconds: 8)
        #expect(platform.alerts.isEmpty)
        vehicleReaches(1)
        await time.advance(seconds: 30)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: 2, destination: "S3")])
        #expect(tracker.arrived == nil)
        vehicleReaches(3)
        await time.advance(seconds: 6)
        #expect(tracker.arrived == nil)
        await time.advance(seconds: 15)
        #expect(tracker.arrived?.currentStopIndex == 3)
        #expect(platform.displays.last == .some(nil))
    }

    /// The first word came two stops ahead, the last one comes right before the stop, once.
    @Test func saysOnceMoreRightBeforeTheStop() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        vehicleReaches(1)
        await time.advance(seconds: 100)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: 2, destination: "S3")])
        // At the stop before it there are two minutes left.
        vehicleReaches(2)
        await time.advance(seconds: 140)
        #expect(platform.alerts.count == 1)
        await time.advance(seconds: 90)
        #expect(platform.alerts.count == 2)
        #expect(platform.alerts.last == .getOff(route: "7", destination: "S3"))
        #expect(platform.alerts.last?.body == "7: S3")
        await time.advance(seconds: 60)
        #expect(platform.alerts.count == 2)
        tracker.stop()
    }

    /// The phone is ahead of the feed, or has none at all.
    @Test(arguments: [true, false]) func thePhoneMaySayTheLastWordToo(online: Bool) async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        func phone(at stop: Double) {
            tracker.note(Fix(lat: 47.5 + stop * 0.009, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        }
        if online { vehicleReaches(1) } else { rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) } }
        await time.advance(seconds: 20)
        phone(at: 2.6)
        #expect(platform.alerts.count == 1)
        // Too soon after the first.
        phone(at: 2.85)
        #expect(platform.alerts.count == 1)
        await time.advance(seconds: 61)
        phone(at: 2.5)
        #expect(platform.alerts.count == 1)
        phone(at: 2.85)
        #expect(platform.alerts.last == .getOff(route: "7", destination: "S3"))
        phone(at: 2.9)
        #expect(platform.alerts.count == 2)
        tracker.stop()
    }

    /// Two stops a street corner apart: as the crow flies the second is near before the first is reached.
    @Test(arguments: [true, false]) func theLastWordWaitsForTheStopInBetween(online: Bool) async throws {
        let tracker = try tracker()
        var ride = journey()
        ride.stops[2].stop.lat = 47.5257
        tracker.start(ride)
        tracker.setDestination(3)
        func phone(at lat: Double) {
            tracker.note(Fix(lat: lat, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        }
        if online { vehicleReaches(1) } else { rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) } }
        await time.advance(seconds: 20)
        phone(at: 47.5235)
        #expect(platform.alerts.count == 1)
        await time.advance(seconds: 61)
        // 220 m to go, with S2 between.
        phone(at: 47.5250)
        phone(at: 47.5257)
        #expect(platform.alerts.count == 1)
        phone(at: 47.5262)
        #expect(platform.alerts.last == .getOff(route: "7", destination: "S3"))
        #expect(platform.alerts.count == 2)
        tracker.stop()
    }

    /// Every stop of a winding line with short and long gaps, the phone alone. Where "the next one" was said, in meters after the stop before.
    static func lastWords(stops: [JourneyStop], shape: String?) throws -> [(index: Int, gap: Double, after: Double?)] {
        let route = try #require(RouteGeometry.build(stops: stops, shape: Polyline.decode(shape)))
        return try (2..<stops.count).map { index in
            nonisolated(unsafe) var now = Date(epoch: 1_790_000_000)
            let platform = FakePlatform(), rides = FakeRides(), from = max(0, index - 4), meters = route.stopMeters
            let clock = TrackerClock(now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(1_000)) })
            var ride = makeJourney("trip", route: TransitRoute(id: "R", shortName: "7"), stops: stops.map { ($0.stop, now) }, current: from)
            for call in stops.indices { ride.stops[call].scheduledArrival = now.addingTimeInterval((meters[call] - meters[from]) / 6) }
            ride.encodedPolyline = shape
            let tracker = RideTracker(rides: rides, database: try Database(path: ":memory:"), platform: platform, clock: clock)
            tracker.start(ride)
            tracker.setDestination(index)
            defer { tracker.stop() }
            var said: Double?
            for place in stride(from: meters[from], to: meters[index], by: 6) {
                now += 1
                let point = route.line.point(at: place)
                tracker.note(Fix(lat: point.lat, lon: point.lon, accuracyMeters: 10, timeMs: now.epochMs, speedMps: 6))
                if said == nil, platform.alerts.contains(where: { if case .getOff = $0 { true } else { false } }) { said = place - meters[index - 1] }
            }
            return (index, meters[index] - meters[index - 1], said)
        }
    }

    @Test func theNextStopIsNeverSaidBeforeTheOneInBetween() throws {
        // Streets of a town: every few stops a corner, now and then a turning loop.
        var place = (x: 0.0, y: 0.0), heading = 0.0
        let stops = (0..<40).map { index in
            let gap = [120.0, 180, 260, 400, 150, 220, 700][index % 7]
            heading += [0.0, 90, 0, -90, 20, 90, -60, 180][index % 8]
            place = (place.x + gap * sin(heading.radians), place.y + gap * cos(heading.radians))
            return JourneyStop(
                stop: makeStop("S\(index)", 47.5 + place.y / 111_195, 19 + place.x / 75_100), sequence: index, scheduledArrival: Date(epoch: 0)
            )
        }
        let words = try Self.lastWords(stops: stops, shape: nil)
        #expect(words.filter { $0.after.map { $0 < 0 } ?? false }.map(\.index) == [])
        #expect(words.count { $0.after != nil } > 30)
    }

    /// Underground only the clock counts the stops, and it may be one ahead.
    @Test func theClockAloneNeverSaysWhichStopIsNext() async throws {
        let tracker = try tracker()
        let ride = journey().settingDestination(3)
        let timetable = try #require(TripTimetable.create(stops: ride.stops, shape: nil))
        tracker.startSchedule(ride, estimator: ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 3, initialDelaySeconds: 0), inRoutine: false)
        await time.advance(seconds: 350)
        #expect(platform.alerts == [
            .approaching(route: "7", stopsRemaining: 2, destination: "S3"), .approaching(route: "7", stopsRemaining: nil, destination: "S3"),
        ])
        tracker.stop()
    }

    // MARK: Word left with the phone

    /// The app may be gone or without a network when the stop comes.
    @Test func thePhoneIsAskedToSpeakUpTwoMinutesBeforeTheStop() async throws {
        let tracker = try tracker()
        let start = time.now
        tracker.start(journey())
        #expect(platform.planned == nil)
        tracker.setDestination(3)
        #expect(platform.planned?.alert == .approaching(route: "7", stopsRemaining: nil, destination: "S3"))
        #expect(platform.planned?.at == start.addingTimeInterval(240))
        // Two minutes late now, and so is the word.
        let late = start.addingTimeInterval(480)
        rides.onRefresh = { journey in
            var copy = journey
            copy.stops[3].predictedArrival = late
            return copy
        }
        await time.advance(seconds: 20)
        #expect(platform.planned?.at == start.addingTimeInterval(360))
        // Another stop, another time. And without one there is nothing to say.
        tracker.setDestination(2)
        #expect(platform.planned?.at == start.addingTimeInterval(120))
        tracker.clearDestination()
        #expect(platform.planned == nil)
        tracker.setDestination(3)
        tracker.stop()
        #expect(platform.planned == nil)
    }

    @Test func whatThePhoneHasSaidIsNotSaidAgain() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) }
        await time.advance(seconds: 250)
        #expect(platform.alerts.isEmpty)
        #expect(platform.planned != nil)
        // The network is back, two stops before the destination.
        vehicleReaches(1)
        await time.advance(seconds: 20)
        #expect(platform.alerts.isEmpty)
        // The last word is another matter.
        vehicleReaches(2)
        await time.advance(seconds: 80)
        #expect(platform.alerts == [.getOff(route: "7", destination: "S3")])
        tracker.stop()
    }

    /// Nobody else can say it: the vehicle is silent and the phone does not know where it is.
    @Test func aPlanThatIsDueIsNotPutOff() async throws {
        let tracker = try tracker()
        let start = time.now
        tracker.start(journey())
        tracker.setDestination(3)
        rides.onRefresh = { journey in
            var copy = journey
            copy.vehicle.stale = true
            return copy
        }
        for _ in 0..<12 {
            await time.advance(seconds: 19)
            #expect(platform.planned?.at == start.addingTimeInterval(240))
        }
        // It is said by now, and stays said.
        await time.advance(seconds: 60)
        #expect(platform.planned?.at == start.addingTimeInterval(240))
        #expect(platform.alerts.isEmpty)
        tracker.stop()
    }

    @Test func aWarningGivenTakesThePlanBack() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        #expect(platform.planned != nil)
        vehicleReaches(1)
        await time.advance(seconds: 10)
        #expect(platform.alerts.count == 1)
        #expect(platform.planned == nil)
        tracker.stop()
    }

    /// Out of a dead spot, with the vehicle at the stop already.
    @Test func theFirstWordFromTheStopItselfSaysToGetOffHere() async throws {
        let tracker = try tracker()
        var ride = journey()
        for index in ride.stops.indices { ride.stops[index].scheduledArrival += 600 }
        tracker.start(ride)
        tracker.setDestination(2)
        rides.onRefresh = { _ in throw URLError(.timedOut) }
        await time.advance(seconds: 60)
        #expect(platform.alerts.isEmpty)
        vehicleReaches(2)
        await time.advance(seconds: 6)
        #expect(platform.alerts == [.getOffHere(route: "7", destination: "S2")])
        #expect(tracker.arrived == nil)
        await time.advance(seconds: 15)
        #expect(tracker.arrived?.currentStopIndex == 2)
        #expect(platform.alerts.count == 1)
        tracker.stop()
    }

    /// The feed may be three minutes behind while the bus pulls in.
    @Test func thePhoneIsAskedEvenWhileTheVehicleSeemsFine() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        vehicleReaches(0)
        await time.advance(seconds: 20)
        tracker.note(Fix(lat: 47.5 + 2.6 * 0.009, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: nil, destination: "S3")])
        tracker.stop()
    }

    @Test func aFastPhoneSpeaksUpEarlierAndAVagueOneAtTheEnd() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) }
        func phone(at stop: Double, accuracy: Double = 10, speed: Double) {
            tracker.note(Fix(lat: 47.5 + stop * 0.009, lon: 19, accuracyMeters: accuracy, timeMs: time.nowMs, speedMps: speed))
        }
        phone(at: 2.2, speed: 5)
        #expect(platform.alerts.isEmpty)
        phone(at: 2.2, speed: 25)
        #expect(platform.alerts.count == 1)
        tracker.stop()

        tracker.start(journey())
        tracker.setDestination(3)
        phone(at: 2.7, accuracy: 90, speed: 5)
        #expect(platform.alerts.isEmpty)
        // iOS has spoken by now, so the last word is what a vague position still adds.
        await time.advance(seconds: 310)
        phone(at: 2.85, accuracy: 90, speed: 5)
        #expect(platform.alerts == [.getOff(route: "7", destination: "S3")])
        tracker.stop()
    }

    // MARK: Cut off by iOS

    @Test func aRideCutOffCanBeGoneOnWith() throws {
        var ride = journey()
        var mark = try #require(RideMark(ride: ride, routine: nil, now: time.now))
        #expect(mark.destinationIndex(in: ride) == nil)
        ride = ride.settingDestination(2)
        mark = try #require(RideMark(ride: ride, routine: nil, now: time.now))
        #expect(mark.name == "7")
        #expect(mark.destination == "S2")
        #expect(mark.endsAt > ride.stops[2].effectiveArrival.addingTimeInterval(600))
        #expect(mark.endsAt <= ride.stops[2].effectiveArrival.addingTimeInterval(1_200))
        // Written once, not with every answer.
        ride.vehicle.lastUpdate = time.now.addingTimeInterval(5)
        #expect(RideMark(ride: ride, routine: nil, now: time.now) == mark)
        #expect(try JSONDecoder().decode(RideMark.self, from: JSONEncoder().encode(mark)) == mark)
        // One stop less in front of it.
        ride.stops.removeFirst()
        #expect(mark.destinationIndex(in: ride) == 1)
        ride.scheduleOnly = true
        #expect(RideMark(ride: ride, routine: nil, now: time.now) == nil)
        #expect(RideMark(ride: nil, routine: nil, now: time.now) == nil)
    }

    // MARK: Made up vehicles

    /// FUTÁR drives a bus it knows nothing of along the timetable. The real one is five minutes late, with the phone on it.
    @Test func aMadeUpVehicleIsNotBelieved() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(2)
        func madeUp(at stop: Int) {
            let time = time
            rides.onRefresh = { journey in
                var copy = journey
                for index in copy.stops.indices { copy.stops[index].predictedArrival = copy.stops[index].scheduledArrival }
                copy.currentStopIndex = stop
                copy.vehicle.lat = 47.5 + Double(stop) * 0.009
                copy.vehicle.lastUpdate = time.now
                return copy.settingDestination(journey.destinationStopIndex)
            }
        }
        func phone(at stop: Double) {
            tracker.note(Fix(lat: 47.5 + stop * 0.009, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        }
        madeUp(at: 1)
        await time.advance(seconds: 10)
        #expect(!tracker.trustsVehicle)
        madeUp(at: 3)
        phone(at: 1)
        await time.advance(seconds: 20)
        #expect(platform.alerts.isEmpty)
        #expect(tracker.arrived == nil)
        phone(at: 1.6)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: nil, destination: "S2")])
        await time.advance(seconds: 61)
        phone(at: 1.9)
        #expect(platform.alerts.last == .getOff(route: "7", destination: "S2"))
        #expect(tracker.arrived == nil)
        for _ in 0..<4 {
            phone(at: 2)
            await time.advance(seconds: 10)
        }
        #expect(tracker.arrived?.currentStopIndex == 2)
        #expect(!platform.alerts.contains(.missedStop))
        tracker.stop()
    }

    @Test func aVehicleWaitingAtItsFirstStopIsRealEvenWhenOnTime() {
        var ride = journey()
        for index in ride.stops.indices { ride.stops[index].predictedArrival = ride.stops[index].scheduledArrival }
        #expect(!ride.isMadeUp(before: false))
        ride.currentStopIndex = 1
        #expect(ride.isMadeUp(before: false))
        ride.stops[3].predictedArrival = ride.stops[3].scheduledArrival.addingTimeInterval(1)
        #expect(!ride.isMadeUp(before: true))
        // The last stop alone says nothing new.
        ride.currentStopIndex = 2
        ride.stops[3].predictedArrival = ride.stops[3].scheduledArrival
        #expect(!ride.isMadeUp(before: false))
        #expect(ride.isMadeUp(before: true))
    }

    // MARK: After the stop

    /// Asleep: the ride is over, and they are still on the bus.
    @Test func whoRidesOnPastTheirStopIsTold() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(2)
        vehicleReaches(2)
        await time.advance(seconds: 15)
        #expect(tracker.arrived != nil)
        #expect(platform.displays.last??.isOver == true)
        platform.withdrawStopAlerts()
        var bus = vehicle(at: 2)
        rides.vehicles = ["trip": bus]
        tracker.note(Fix(lat: 47.5 + 2.1 * 0.009, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        await time.settle()
        #expect(platform.alerts.isEmpty)
        await time.advance(seconds: 40)
        bus.lat = 47.5 + 2.45 * 0.009
        bus.lastUpdate = time.now
        rides.vehicles = ["trip": bus]
        tracker.note(Fix(lat: 47.5 + 2.5 * 0.009, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        await time.settle()
        #expect(platform.alerts == [.missedStop])
        #expect(platform.displays.last == .some(nil))
        tracker.stop()
    }

    @Test func whoGotOffAndTookAnotherBusIsLeftAlone() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(2)
        vehicleReaches(2)
        await time.advance(seconds: 15)
        platform.withdrawStopAlerts()
        rides.vehicles = ["trip": vehicle(at: 3)]
        tracker.note(Fix(lat: 47.5 + 2 * 0.009, lon: 19.008, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        await time.settle()
        #expect(platform.alerts.isEmpty)
        await time.advance(seconds: 160)
        #expect(platform.displays.last == .some(nil))
        tracker.stop()
    }

    @Test func aRideThatEndsInThePocketSaysWhy() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        platform.isInForeground = false
        rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) }
        await time.advance(seconds: 91 * 60)
        #expect(tracker.error != nil)
        #expect(platform.alerts == [.ended(tracker.error ?? "")])
    }

    @Test func aStopAlreadyTwiceAnnouncedIsForgottenForAnotherOne() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(2)
        vehicleReaches(1)
        await time.advance(seconds: 210)
        #expect(platform.alerts.last == .getOff(route: "7", destination: "S2"))
        tracker.setDestination(3)
        #expect(platform.alerts.isEmpty)
        await time.advance(seconds: 15)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: 2, destination: "S3")])
        tracker.stop()
    }

    @Test func anotherDestinationTakesBackWhatWasSaidOfTheFirst() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(2)
        vehicleReaches(1)
        await time.advance(seconds: 15)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: 1, destination: "S2")])
        tracker.setDestination(3)
        #expect(platform.alerts.isEmpty)
        tracker.stop()
    }

    @Test func aRideFarPastItsTimeSaysWhyItEnded() async throws {
        let tracker = try tracker(), ride = journey()
        tracker.start(ride)
        vehicleReaches(0)
        await time.advance(seconds: Double(TrackingRelevance.maxTrackingMs(ride, now: time.now)) / 1_000 + 60)
        #expect(!tracker.isActive)
        #expect(tracker.error != nil)
    }

    /// Two stops of an express train are half an hour apart.
    @Test func aLongWayToTheLastTwoStopsWarnsLater() async throws {
        let tracker = try tracker()
        let start = time.now, first = vehicle(at: 0)
        tracker.start(makeJourney(
            "trip", route: TransitRoute(id: "R", shortName: "IR"),
            stops: (0..<3).map { (makeStop("S\($0)", 47.5 + Double($0) * 0.4), start.addingTimeInterval(Double($0) * 1_200)) },
            vehicle: first
        ))
        tracker.setDestination(2)
        rides.onRefresh = { [time] journey in
            var copy = journey
            copy.vehicle.lastUpdate = time.now
            return copy
        }
        await time.advance(seconds: 30 * 60)
        #expect(platform.alerts.isEmpty)
        await time.advance(seconds: 5 * 60)
        #expect(platform.alerts == [.approaching(route: "IR", stopsRemaining: 2, destination: "S2")])
        tracker.stop()
    }

    @Test func passingTheDestinationWarnsInsteadOfArriving() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(1)
        vehicleReaches(2)
        await time.advance(seconds: 60)
        #expect(tracker.arrived == nil)
        #expect(platform.alerts == [.missedStop])
        tracker.stop()
    }

    /// Past the stop in a dead spot, and on to the end of the line.
    @Test func whoRidesToTheTerminusDidNotGetOffBefore() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(1)
        vehicleReaches(2)
        await time.advance(seconds: 30)
        #expect(platform.alerts == [.missedStop])
        vehicleReaches(3)
        await time.advance(seconds: 40)
        #expect(tracker.arrived?.currentStopIndex == 3)
        #expect(tracker.arrived?.destinationStop?.stop.name == "S3")
        tracker.stop()
    }

    @Test func givesUpAfterSixFailuresInTheForegroundOnly() async throws {
        let tracker = try tracker()
        rides.onRefresh = { _ in throw APIError.rejected("A járathoz nem érkezett adat.") }
        platform.isInForeground = false
        tracker.start(journey())
        await time.advance(seconds: 300)
        #expect(tracker.isActive)
        #expect(platform.displays.last??.stale == true)
        #expect(tracker.isStale)
        platform.isInForeground = true
        await time.advance(seconds: 60)
        #expect(!tracker.isActive)
        #expect(tracker.error != nil)
    }

    @Test func comingBackFarFromTheBusEndsTheRide() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        vehicleReaches(1)
        // They were on it.
        let bus = try #require(tracker.journey?.stops[1].stop)
        tracker.note(Fix(lat: bus.lat, lon: bus.lon, accuracyMeters: 10, timeMs: time.nowMs))
        await time.advance(seconds: 10)
        tracker.enteredBackground()
        await time.advance(seconds: 240)
        platform.fix = Fix(lat: 47.6, lon: 19.3, accuracyMeters: 10, timeMs: time.nowMs)
        tracker.enteredForeground()
        await tracker.refreshNow()
        #expect(!tracker.isActive)
        // Never without a word: the rider would find nothing at all in the app.
        #expect(tracker.error != nil)
    }

    /// Whoever looks after a bus from home is as far from it as before: opening the app from the notification must find the ride.
    @Test func aRideFollowedFromAfarGoesOn() async throws {
        let tracker = try tracker()
        func home() -> Fix { Fix(lat: 47.6, lon: 19.3, accuracyMeters: 10, timeMs: time.nowMs) }
        tracker.start(journey())
        tracker.setDestination(3)
        tracker.note(home())
        vehicleReaches(0)
        tracker.enteredBackground()
        await time.advance(seconds: 240)
        platform.fix = home()
        tracker.note(home())
        tracker.enteredForeground()
        await tracker.refreshNow()
        #expect(tracker.isActive)
        #expect(tracker.error == nil)
        await time.advance(seconds: 30)
        #expect(tracker.isActive)
        // And it ends like any other.
        vehicleReaches(3)
        platform.fix = home()
        await time.advance(seconds: 40)
        #expect(tracker.arrived != nil)
        #expect(!platform.alerts.contains(.missedStop))
    }

    /// Underground nobody knows where the phone is: the warning still has to come.
    @Test func aLookAtTheAppDoesNotSilenceTheWarning() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        vehicleReaches(0)
        tracker.enteredBackground()
        await time.advance(seconds: 240)
        tracker.enteredForeground()
        await tracker.refreshNow()
        tracker.enteredBackground()
        await time.advance(seconds: 20 * 60)
        #expect(tracker.isActive)
        vehicleReaches(2)
        await time.advance(seconds: 30)
        // The first word was the phone's own, when the stop was due.
        #expect(platform.alerts == [.getOff(route: "7", destination: "S3")])
        vehicleReaches(3)
        await time.advance(seconds: 40)
        #expect(tracker.arrived != nil)
    }

    @Test func withoutADestinationTheRideEndsAtTheTerminus() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        vehicleReaches(3)
        await time.advance(seconds: 40)
        #expect(tracker.arrived?.currentStopIndex == 3)
    }

    /// Vehicles leave the feed at the end of their trip.
    @Test func aVehicleGoneAtTheTerminusHasArrived() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        rides.onRefresh = { journey in
            var copy = journey
            copy.currentStopIndex = 2
            copy.vehicle.stale = true
            return copy
        }
        await time.advance(seconds: 8 * 60)
        #expect(tracker.arrived == nil)
        await time.advance(seconds: 2 * 60)
        #expect(tracker.arrived != nil)
    }

    /// Without a vehicle FUTÁR answers with the timetable, which knows nothing of the delay.
    @Test func aLateVehicleGoneFromTheFeedIsStillOnItsWay() async throws {
        let tracker = try tracker()
        var late = journey(2)
        let planned = late.stops[3].scheduledArrival
        late.stops[3].predictedArrival = planned.addingTimeInterval(12 * 60)
        tracker.start(late)
        rides.onRefresh = { journey in
            var copy = journey
            copy.stops[3].predictedArrival = nil
            copy.vehicle.stale = true
            return copy
        }
        await time.advance(seconds: 14 * 60)
        #expect(tracker.arrived == nil)
        await time.advance(seconds: 8 * 60)
        #expect(tracker.arrived != nil)
    }

    @Test func aMissedStopIsToldAgainForTheNextDestination() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(1)
        vehicleReaches(2)
        await time.advance(seconds: 20)
        #expect(platform.alerts == [.missedStop])
        // The lock screen goes on with the terminus.
        #expect(platform.displays.last??.title == "S3")
        tracker.setDestination(3)
        tracker.stop()
    }

    @Test func aTrainThatGetsLaterIsFollowedToTheEnd() async throws {
        let tracker = try tracker()
        let start = time.now
        tracker.start(makeJourney(
            "trip", route: TransitRoute(id: "R", shortName: "IR"),
            stops: [(makeStop("A", 47.5), start), (makeStop("B", 47.9), start.addingTimeInterval(100 * 60))], vehicle: vehicle(at: 0)
        ))
        rides.onRefresh = { [time] journey in
            var copy = journey
            copy.stops[1].predictedArrival = start.addingTimeInterval(140 * 60)
            copy.vehicle.lastUpdate = time.now
            return copy
        }
        await time.advance(seconds: 135 * 60)
        #expect(tracker.isActive)
        await time.advance(seconds: 40 * 60)
        #expect(!tracker.isActive)
    }

    /// Between two far stations only the train is near, and its position is old.
    @Test func aFastTrainKeepsItsRider() {
        let now = Date(epoch: 1_000_000)
        var train = TrackedVehicle(vehicleId: "ic", tripId: "t", routeId: "IC", lat: 47.3, lon: 20.5)
        train.lastUpdate = now.addingTimeInterval(-35)
        let ride = makeJourney(
            "t", route: TransitRoute(id: "IC", shortName: "IC"),
            stops: [(makeStop("A", 47.17, 20.2), now), (makeStop("B", 47.5, 20.9), now.addingTimeInterval(1_200))], vehicle: train
        )
        func decide(_ lat: Double) -> TrackingRelevance.Decision {
            TrackingRelevance.evaluate(ride, user: .init(lat: lat, lon: 20.5, accuracyMeters: 10, timestampMs: now.epochMs), now: now)
        }
        #expect(decide(47.313) == .unknown) // 1.4 km ahead of a 35 s old position
        #expect(decide(47.4) == .irrelevant)
    }

    @Test func aTimetableRideWarnsAndCountsLikeALiveOne() async throws {
        let tracker = try tracker()
        let ride = journey().settingDestination(3)
        let timetable = try #require(TripTimetable.create(stops: ride.stops, shape: nil))
        tracker.startSchedule(ride, estimator: ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 3, initialDelaySeconds: 0), inRoutine: false)
        await time.advance(seconds: 60)
        #expect(tracker.journey?.currentStopIndex == 0)
        #expect(tracker.journey?.isUnderway == true)
        #expect(platform.alerts.isEmpty)
        await time.advance(seconds: 90)
        #expect(tracker.journey?.stopsRemaining == 2)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: 2, destination: "S3")])
        await time.advance(seconds: 5 * 60)
        #expect(tracker.arrived?.currentStopIndex == 3)
    }

    /// Five minutes in a tunnel with the app open.
    @Test(arguments: [URLError(.notConnectedToInternet) as any Error, APIError.http(503)])
    func anOutageDoesNotEndTheRide(_ outage: any Error) async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        rides.onRefresh = { _ in throw outage }
        await time.advance(seconds: 5 * 60)
        #expect(tracker.isActive)
        #expect(tracker.isStale)
        #expect(tracker.error == nil)
        vehicleReaches(1)
        await time.advance(seconds: 20)
        #expect(!tracker.isStale)
        #expect(tracker.journey?.destinationStopIndex == 3)
        tracker.stop()
    }

    @Test func withoutAConnectionThePhoneNoticesTheStop() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) }
        func phone(at stop: Double, accuracy: Double = 10) {
            tracker.note(Fix(lat: 47.5 + stop * 0.009, lon: 19, accuracyMeters: accuracy, timeMs: time.nowMs, speedMps: 8))
        }
        await time.advance(seconds: 20)
        phone(at: 1)
        #expect(platform.alerts.isEmpty)
        phone(at: 2.7, accuracy: 300)
        #expect(platform.alerts.isEmpty)
        phone(at: 2.7)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: nil, destination: "S3")])
        #expect(platform.alerts[0].body == "7: hamarosan S3, készülj a leszálláshoz.")
        phone(at: 2.8)
        await time.advance(seconds: 20)
        #expect(platform.alerts.count == 1)
        tracker.stop()
    }

    /// Where they change there is no network, or the bus went silent a while ago. The next ride can only be looked for once this one is over.
    @Test(arguments: [true, false]) func withoutFreshWordThePhoneNoticesTheArrival(online: Bool) async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(2)
        await time.advance(seconds: 100)
        let last = time.now
        if online {
            rides.onRefresh = { journey in
                var copy = journey
                copy.vehicle.lastUpdate = last
                return copy
            }
        } else { rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) } }
        func phone(at stop: Double) {
            tracker.note(Fix(lat: 47.5 + stop * 0.009, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 0))
        }
        await time.advance(seconds: 70)
        phone(at: 1.8)
        await time.advance(seconds: 20)
        #expect(tracker.arrived == nil)
        for _ in 0..<4 where tracker.arrived == nil {
            phone(at: 2)
            await time.advance(seconds: 10)
        }
        #expect(tracker.arrived?.currentStopIndex == 2)
        #expect(tracker.arrived?.destinationStopIndex == 2)
        #expect(!platform.alerts.contains(.missedStop))
        tracker.stop()
    }

    /// The connection is fine, but the vehicle has nothing to say.
    @Test func aQuietVehicleLeavesTheWarningToThePhone() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(3)
        rides.onRefresh = { journey in
            var copy = journey
            copy.vehicle.stale = true
            return copy
        }
        await time.advance(seconds: 20)
        #expect(!tracker.isStale)
        tracker.note(Fix(lat: 47.509, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        #expect(platform.alerts.isEmpty)
        tracker.note(Fix(lat: 47.5243, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: nil, destination: "S3")])
        await time.advance(seconds: 20)
        #expect(platform.alerts.count == 1)
        tracker.stop()
    }

    /// Out and back: the last stop is across the road from the first.
    private func loop() -> OnboardJourney {
        makeJourney(
            "trip", route: TransitRoute(id: "R", shortName: "7"),
            stops: [0, 1, 2, 3, 3.2, 2.2, 1.2, 0.2].enumerated().map { (makeStop("S\($0)", 47.5 + $1 * 0.009), time.now.addingTimeInterval(Double($0) * 60)) },
            vehicle: vehicle(at: 0)
        ).settingDestination(7)
    }

    @Test func passingNearTheDestinationOnALoopIsNoWarning() async throws {
        let tracker = try tracker()
        tracker.start(loop())
        vehicleReaches(0)
        await time.advance(seconds: 30)
        #expect(platform.alerts.isEmpty)
        rides.onRefresh = { [time] journey in
            var copy = journey
            copy.currentStopIndex = 5
            copy.vehicle.lat = 47.5198
            copy.vehicle.lastUpdate = time.now
            return copy.settingDestination(7)
        }
        await time.advance(seconds: 240)
        #expect(platform.alerts == [.approaching(route: "7", stopsRemaining: 2, destination: "S7")])
        tracker.stop()
    }

    @Test func onALoopThePhoneWaitsForTheRightPassToo() async throws {
        let tracker = try tracker()
        tracker.start(loop())
        rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) }
        await time.advance(seconds: 20)
        #expect(tracker.isStale)
        tracker.note(Fix(lat: 47.5005, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        #expect(platform.alerts.isEmpty)
        await time.advance(seconds: 270)
        tracker.note(Fix(lat: 47.505, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        #expect(platform.alerts.isEmpty)
        // By now iOS has said the first word. This time it is the right pass.
        await time.advance(seconds: 80)
        tracker.note(Fix(lat: 47.5025, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 8))
        #expect(platform.alerts == [.getOff(route: "7", destination: "S7")])
        tracker.stop()
    }

    /// The feed jumped past the stop while the rider got off there.
    @Test func whoGotOffIsNotToldTheyMissedTheStop() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(1)
        vehicleReaches(0)
        await time.advance(seconds: 6)
        tracker.note(Fix(lat: 47.509, lon: 19, accuracyMeters: 10, timeMs: time.nowMs))
        await time.advance(seconds: 10)
        tracker.note(Fix(lat: 47.509, lon: 19, accuracyMeters: 10, timeMs: time.nowMs))
        vehicleReaches(2)
        await time.advance(seconds: 15)
        #expect(!platform.alerts.contains(.missedStop))
        #expect(tracker.arrived?.currentStopIndex == 1)
        #expect(platform.displays.last == .some(nil))
    }

    /// Opened again at home, long after getting off without a connection.
    @Test func farFromAVehicleThatWentOnTheRideIsOver() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        tracker.setDestination(1)
        rides.onRefresh = { _ in throw URLError(.notConnectedToInternet) }
        await time.advance(seconds: 240)
        #expect(tracker.isActive)
        platform.fix = Fix(lat: 47.6, lon: 19.3, accuracyMeters: 10, timeMs: time.nowMs)
        vehicleReaches(2)
        await tracker.refreshNow()
        #expect(!platform.alerts.contains(.missedStop))
        #expect(tracker.arrived != nil)
    }

    @Test func goingOnWithLiveDataDoesNotWarnTwice() async throws {
        let tracker = try tracker()
        let ride = journey().settingDestination(3)
        let timetable = try #require(TripTimetable.create(stops: ride.stops, shape: nil))
        tracker.startSchedule(
            ride, estimator: ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 3, initialDelaySeconds: 0),
            inRoutine: false, takeOverLive: true
        )
        await time.advance(seconds: 125)
        #expect(platform.alerts.count == 1)
        // The vehicle shows up where the phone is.
        tracker.note(Fix(lat: 47.509, lon: 19, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 5))
        rides.vehicles["trip"] = vehicle(at: 1)
        rides.journeys["trip"] = journey(1)
        vehicleReaches(1)
        await time.advance(seconds: 60)
        #expect(tracker.journey?.scheduleOnly == false)
        #expect(tracker.journey?.stopsRemaining == 2)
        #expect(platform.alerts.count == 1)
        tracker.stop()
    }

    @Test func aSingleRideEndsAfterItsTimeIsUp() async throws {
        let tracker = try tracker()
        tracker.start(journey())
        vehicleReaches(1)
        await time.advance(seconds: 89 * 60)
        #expect(tracker.isActive)
        await time.advance(seconds: 3 * 60)
        #expect(!tracker.isActive)
    }

    @Test func storesHowFarTheRideWent() async throws {
        let database = try Database(path: ":memory:")
        let tracker = RideTracker(rides: rides, database: database, platform: platform, clock: time.clock)
        let ride = journey()
        tracker.start(ride)
        await tracker.recordBoarding(ride)
        vehicleReaches(2)
        await time.advance(seconds: 8)
        tracker.stop()
        for _ in 0..<5 { await time.settle() }
        let row = try #require(try await database.boardings().first)
        #expect(row.vehicleId == "bus")
        #expect(row.routeShortName == "7")
        #expect(row.distanceMeters == 2_002)
    }

    @Test func durationCapFollowsTheTimetable() {
        let now = Date(epoch: 1_000_000)
        func cap(_ minutes: Int?) -> Int {
            let stops = minutes.map { [(makeStop("a"), now), (makeStop("b"), now.addingTimeInterval(Double($0) * 60))] } ?? []
            return TrackingRelevance.maxTrackingMs(makeJourney("t", route: TransitRoute(id: "IR", shortName: "IR"), stops: stops), now: now) / 60_000
        }
        #expect(cap(25) == 90)
        #expect(cap(206) == 236) // Budapest-Nyugati to Debrecen, IR
        #expect(cap(900) == 480)
        #expect(cap(nil) == 90)
    }
}
}
