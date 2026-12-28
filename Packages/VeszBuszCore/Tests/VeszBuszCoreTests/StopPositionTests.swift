import Foundation
import Testing
@testable import VeszBuszCore

/// The feeds name the stop a vehicle heads for, the journey counts from the
/// one behind it.
@Suite struct StopPositionTests {
    private let recordedAt = Date(epoch: 1_796_483_700)

    /// A trip as FUTÁR sent it, names and places changed: 56% of the way to stop 16.
    private func entry(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> FutarTripEntry {
        let url = try #require(Bundle.module.url(forResource: "trip_on_the_way", withExtension: "json", subdirectory: "Fixtures"))
        var root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var vehicle = try #require(entry["vehicle"] as? [String: Any])
        change(&vehicle)
        entry["vehicle"] = vehicle
        data["entry"] = entry
        root["data"] = data
        let body = try JSONSerialization.data(withJSONObject: root)
        return try #require(JSONDecoder().decode(FutarResponse<FutarTripEntry>.self, from: body).data?.entry)
    }

    private func journey(_ entry: FutarTripEntry) -> OnboardJourney {
        makeJourney(
            "trip", route: TransitRoute(id: "BKK_0010", shortName: "1"),
            stops: entry.calls.map { (makeStop($0.stopId ?? ""), $0.scheduledArrivalDate ?? recordedAt) },
            sequences: entry.calls.map { $0.stopSequence ?? 0 }
        ).settingDestination(17)
    }

    @Test func onTheWayTheStopBehindIsTheCurrentOne() throws {
        let entry = try entry()
        let moved = VehicleRepository.merging(entry, into: journey(entry), now: recordedAt)
        #expect(moved.currentStopIndex == 14)
        #expect(moved.nextStop?.stop.id == "BKK_F00016")
        #expect(moved.isUnderway)
        // Two more, then the destination.
        #expect(moved.stopsRemaining == 3)
        #expect(RideDisplay(moved, boardIndex: 10, stale: false)?.nextStop == moved.stops[15].stop.name)
    }

    @Test(arguments: [["status": "STOPPED_AT"], ["stopDistancePercent": 100]] as [[String: any Sendable]])
    func standingInTheStopCountsItAsReached(change: [String: any Sendable]) throws {
        let entry = try entry { $0.merge(change) { $1 } }
        let moved = VehicleRepository.merging(entry, into: journey(entry), now: recordedAt)
        #expect(moved.currentStopIndex == 15)
        #expect(!moved.isUnderway)
        #expect(moved.stopsRemaining == 2)
    }

    @Test func aReachedStopStaysReached() throws {
        let entry = try entry()
        var before = journey(entry)
        before.currentStopIndex = 15
        #expect(VehicleRepository.merging(entry, into: before, now: recordedAt).currentStopIndex == 15)
    }

    /// Buses park short of the terminus, and the feed keeps them on the way. A late one far from its stop is not there yet.
    @Test func anArrivalWellPastCountsAsReachedNearTheStop() throws {
        let entry = try entry()
        let late = Date(epoch: 1_796_483_743 + 45)
        var before = journey(entry)
        (before.stops[15].stop.lat, before.stops[15].stop.lon) = (47.503092, 19.087202)
        #expect(VehicleRepository.merging(entry, into: before, now: late).currentStopIndex == 15)
        before.stops[15].stop.lat = 47.499
        #expect(VehicleRepository.merging(entry, into: before, now: late).currentStopIndex == 14)
        // Nobody rides past the last stop, wherever they park.
        before.stops = Array(before.stops[...15])
        #expect(VehicleRepository.merging(entry, into: before, now: late).currentStopIndex == 15)
    }

    @Test func aTrainHeadingForItsFirstStopIsNotBeforeIt() {
        #expect(TrainPlace(stop: 0, approaching: true).lastReached == 0)
        #expect(TrainPlace(stop: 4, approaching: true).lastReached == 3)
        #expect(TrainPlace(stop: 4, approaching: false).lastReached == 4)
    }
}
