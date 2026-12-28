import Foundation
import Testing
@testable import VeszBuszCore

private let now = Date(epoch: 1_000_000)
private func updatedAt(_ offsetSeconds: Int) -> TrackedVehicle {
    TrackedVehicle(vehicleId: "v", tripId: "t", routeId: "r", lat: 47.5, lon: 19.1, lastUpdate: Date(epoch: now.epochSeconds + offsetSeconds))
}

@Suite struct TrackedVehicleTests {
    @Test func positionAFewSecondsAheadOfALaggingPhoneClockIsFresh() {
        #expect(updatedAt(5).hasFreshPosition(now: now, maxAgeSeconds: 120))
        #expect(updatedAt(45).hasFreshPosition(now: now, maxAgeSeconds: 120))
    }
    @Test func positionFarInTheFutureOrTooOldIsNotFresh() {
        #expect(!(updatedAt(10 * 60).hasFreshPosition(now: now, maxAgeSeconds: 120)))
        #expect(!(updatedAt(-121).hasFreshPosition(now: now, maxAgeSeconds: 120)))
        #expect(updatedAt(-120).hasFreshPosition(now: now, maxAgeSeconds: 120))
    }
}
