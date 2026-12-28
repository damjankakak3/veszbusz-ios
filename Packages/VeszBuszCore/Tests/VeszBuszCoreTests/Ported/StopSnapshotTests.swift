import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct StopSnapshotTests {
    @Test func cachedHourCanServeHalfHourWithoutLeakingPastOrLaterDepartures() {
        let now = Date(epoch: 10_000)
        func arrival(_ offset: Int) -> StopArrival {
            StopArrival(
                tripId: "\(offset)", routeId: "", routeShortName: "", headsign: "",
                scheduledArrival: Date(epoch: now.epochSeconds + offset)
            )
        }
        let snapshot = StopSnapshot(arrivals: [arrival(-1), arrival(60), arrival(1800), arrival(2700)], alerts: [])
        #expect(snapshot.withinWindow(now: now, minutesAhead: 30).arrivals.map { $0.tripId } == ["60", "1800"])
        #expect(snapshot.withinWindow(now: now, minutesAhead: 60).arrivals.count == 3)
        #expect(snapshot.withinWindow(now: Date(epoch: 12_000), minutesAhead: 30).arrivals.map { $0.tripId } == ["2700"])
    }
}
