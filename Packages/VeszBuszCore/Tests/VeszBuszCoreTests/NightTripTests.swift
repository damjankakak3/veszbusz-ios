import Foundation
import Testing
@testable import VeszBuszCore

/// After midnight FUTÁR knows a trip on two dates, and only one is on the road.
@Suite struct NightTripTests {
    private static let halfPastMidnight = Date(timeIntervalSince1970: 1_798_155_000)

    /// The trip leaves at 23:50 and arrives at 01:10, on whichever date is asked.
    private static func answer(_ path: String, liveOn live: String?) -> HTTPResult {
        let day = path.contains("date=20261224") ? "20261224" : "20261225"
        let start = 1_798_152_600 + (day == "20261224" ? 0 : 86_400)
        let vehicle = day == live ? #""vehicle":{"vehicleId":"V1","stopId":"A","location":{"lat":47.5,"lon":19.0}},"# : ""
        return .json("""
        {"status":"OK","code":200,"data":{"entry":{"tripId":"T1",\(vehicle)"stopTimes":[
        {"stopId":"A","stopSequence":0,"arrivalTime":\(start),"departureTime":\(start)},
        {"stopId":"B","stopSequence":1,"arrivalTime":\(start + 4_800),"departureTime":\(start + 4_800)}]},"references":{}}}
        """)
    }

    private func firstStop(liveOn live: String?) async throws -> Date? {
        let server = FakeServer { Self.answer($0.path, liveOn: live) }
        let core = try await AppCore(config: testConfig, databasePath: nil, store: MemoryStore(), secrets: MemoryStore(), transport: server, streams: server)
        return try await core.vehicles.tripStopTimes("T1", departureAt: Self.halfPastMidnight).first?.scheduled
    }

    @Test func aRideFromBeforeMidnightIsFoundUnderYesterday() async throws {
        #expect(Budapest.clock(Self.halfPastMidnight) == "00:30")
        #expect(try await firstStop(liveOn: "20261224") == Date(timeIntervalSince1970: 1_798_152_600))
    }

    /// The day found once is asked again, so the times cannot jump by a day.
    @Test func aFollowedRideStaysOnItsDay() async throws {
        let server = FakeServer { Self.answer($0.path, liveOn: "20261224") }
        let core = try await AppCore(config: testConfig, databasePath: nil, store: MemoryStore(), secrets: MemoryStore(), transport: server, streams: server)
        let ride = try await core.vehicles.journey(tripId: "T1", departure: Self.halfPastMidnight)
        #expect(ride.serviceDay == "20261224")
        let before = server.requests.count
        let fresh = try await core.vehicles.refresh(ride)
        #expect(server.requests.dropFirst(before).map { $0.path.contains("date=20261224") } == [true])
        #expect(fresh.stops[0].scheduledArrival == ride.stops[0].scheduledArrival)

        // A gap in the feed keeps the last place and says so.
        server.handler = { Self.answer($0.path, liveOn: nil) }
        let gap = try await core.vehicles.journey(tripId: "T1", previous: fresh)
        #expect(gap.vehicle.lat == 47.5)
        #expect(gap.vehicle.stale)
    }

    /// The Sunday the clocks go forward has 23 hours.
    @Test func theDayBeforeASpringMondayIsSunday() {
        let night = Date(timeIntervalSince1970: 1_806_273_000) // 2027-03-29 00:30 in Budapest
        #expect(Budapest.serviceDate(night) == "20270329")
        #expect(Budapest.serviceDate(Budapest.previousDay(night)) == "20270328")
    }

    /// Yesterday's run is the one on the road, and today's must not stand in for it.
    @Test func aDayThatDoesNotAnswerIsNoReasonToShowTheOther() async throws {
        let server = FakeServer { $0.path.contains("date=20261224") ? HTTPResult(status: 502, data: Data()) : Self.answer($0.path, liveOn: nil) }
        let core = try await AppCore(config: testConfig, databasePath: nil, store: MemoryStore(), secrets: MemoryStore(), transport: server, streams: server)
        await #expect(throws: (any Error).self) { try await core.vehicles.tripStopTimes("T1", departureAt: Self.halfPastMidnight) }
    }

    /// Later in the day yesterday's run is over: one request is enough.
    @Test func yesterdayIsNotAskedOnceItIsOver() async throws {
        let server = FakeServer { Self.answer($0.path, liveOn: nil) }
        let core = try await AppCore(config: testConfig, databasePath: nil, store: MemoryStore(), secrets: MemoryStore(), transport: server, streams: server)
        _ = try await core.vehicles.journey(tripId: "T1", departure: Self.halfPastMidnight.addingTimeInterval(8 * 3_600))
        #expect(server.requests.count == 1)
    }

    @Test func withoutAVehicleTheRunAtThatTimeCounts() async throws {
        #expect(try await firstStop(liveOn: nil) == Date(timeIntervalSince1970: 1_798_152_600))
    }

    @Test func aVehicleUnderTodayStaysToday() async throws {
        #expect(try await firstStop(liveOn: "20261225") == Date(timeIntervalSince1970: 1_798_239_000))
    }
}
