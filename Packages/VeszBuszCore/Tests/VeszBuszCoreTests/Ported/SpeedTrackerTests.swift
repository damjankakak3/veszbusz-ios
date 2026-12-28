import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = 1_800_000_000_000

/// The first reading of a new tracker that only has a GPS sample.
private func reading(_ gps: GpsSample, nowMs: Int) -> SpeedReading {
    var tracker = SpeedTracker()
    return tracker.update(vehicleMeters: nil, vehicleUpdateMs: nil, gps: gps, nowMs: nowMs)
}

@Suite struct SpeedTrackerTests {
    @Test func freshAccurateGpsWins() {
        let r = reading(GpsSample(speedMps: 10, accuracyMeters: 8, timestampMs: t0), nowMs: t0 + 2_000)
        #expect(r.source == SpeedSource.gps)
        #expect(abs((36.0) - (r.kmh!)) <= 0.01)
    }
    @Test func staleOrInaccurateGpsIsIgnored() {
        #expect(reading(GpsSample(speedMps: 10, accuracyMeters: 8, timestampMs: t0), nowMs: t0 + 10_001) == SpeedReading.none)
        #expect(reading(GpsSample(speedMps: 10, accuracyMeters: 51, timestampMs: t0), nowMs: t0) == SpeedReading.none)
        #expect(reading(GpsSample(speedMps: nil, accuracyMeters: 5, timestampMs: t0), nowMs: t0) == SpeedReading.none)
    }
    @Test func estimatesFromVehicleMovementWhenNoGps() {
        var tracker = SpeedTracker()
        _ = tracker.update(vehicleMeters: 1_000.0, vehicleUpdateMs: t0, gps: nil, nowMs: t0)
        // 200 m in 10 s = 72 km/h
        let r = tracker.update(vehicleMeters: 1_200.0, vehicleUpdateMs: t0 + 10_000, gps: nil, nowMs: t0 + 10_500)
        #expect(r.source == SpeedSource.estimated)
        #expect(abs((72.0) - (r.kmh!)) <= 0.01)
    }
    @Test func estimateRejectsOutOfRangeIntervalsAndExpires() {
        var tracker = SpeedTracker()
        _ = tracker.update(vehicleMeters: 0.0, vehicleUpdateMs: t0, gps: nil, nowMs: t0)
        #expect(tracker.update(vehicleMeters: 50.0, vehicleUpdateMs: t0 + 3_000, gps: nil, nowMs: t0 + 3_000).kmh == nil) // dt < 5 s
        var ok = SpeedTracker()
        _ = ok.update(vehicleMeters: 0.0, vehicleUpdateMs: t0, gps: nil, nowMs: t0)
        _ = ok.update(vehicleMeters: 100.0, vehicleUpdateMs: t0 + 10_000, gps: nil, nowMs: t0 + 10_000)
        #expect(ok.update(vehicleMeters: 100.0, vehicleUpdateMs: t0 + 10_000, gps: nil, nowMs: t0 + 100_001).kmh == nil) // 90 s after last update
    }
    @Test func aJumpOfTheFeedIsNotASpeed() {
        // A train reported 1.6 km further after 20 s was late with its place, and does not go 288 km/h.
        var train = SpeedTracker()
        _ = train.update(vehicleMeters: 0, vehicleUpdateMs: t0, gps: nil, nowMs: t0, fastestKmh: 165)
        #expect(train.update(vehicleMeters: 1_600, vehicleUpdateMs: t0 + 20_000, gps: nil, nowMs: t0 + 20_000, fastestKmh: 165) == .none)
        let next = train.update(vehicleMeters: 2_200, vehicleUpdateMs: t0 + 40_000, gps: nil, nowMs: t0 + 40_000, fastestKmh: 165)
        #expect(abs((next.kmh ?? 0) - 108) <= 0.01)
        // What a train may do, a bus may not.
        var bus = SpeedTracker()
        _ = bus.update(vehicleMeters: 0, vehicleUpdateMs: t0, gps: nil, nowMs: t0)
        #expect(bus.update(vehicleMeters: 800, vehicleUpdateMs: t0 + 20_000, gps: nil, nowMs: t0 + 20_000) == .none)
    }
    @Test func smoothsOverThreeNewSamplesAndIgnoresRepeats() {
        var tracker = SpeedTracker()
        _ = tracker.update(vehicleMeters: nil, vehicleUpdateMs: nil, gps: GpsSample(speedMps: 10, accuracyMeters: 5, timestampMs: t0), nowMs: t0)
        _ = tracker.update(vehicleMeters: nil, vehicleUpdateMs: nil, gps: GpsSample(speedMps: 10, accuracyMeters: 5, timestampMs: t0), nowMs: t0 + 1_000) // same fix again: ignored
        _ = tracker.update(vehicleMeters: nil, vehicleUpdateMs: nil, gps: GpsSample(speedMps: 20, accuracyMeters: 5, timestampMs: t0 + 3_000), nowMs: t0 + 3_000)
        let r = tracker.update(vehicleMeters: nil, vehicleUpdateMs: nil, gps: GpsSample(speedMps: 30, accuracyMeters: 5, timestampMs: t0 + 6_000), nowMs: t0 + 6_000)
        #expect(abs((72.0) - (r.kmh!)) <= 0.01) // mean of 36, 72, 108
    }
    @Test func switchingSourceResetsSmoothing() {
        var tracker = SpeedTracker()
        _ = tracker.update(vehicleMeters: 0.0, vehicleUpdateMs: t0, gps: nil, nowMs: t0)
        _ = tracker.update(vehicleMeters: 100.0, vehicleUpdateMs: t0 + 10_000, gps: nil, nowMs: t0 + 10_000) // 36 km/h estimated
        let r = tracker.update(vehicleMeters: 100.0, vehicleUpdateMs: t0 + 10_000, gps: GpsSample(speedMps: 25, accuracyMeters: 5, timestampMs: t0 + 11_000), nowMs: t0 + 11_000)
        #expect(r.source == SpeedSource.gps)
        #expect(abs((90.0) - (r.kmh!)) <= 0.01)
    }
    @Test func speedAccuracyDecidesWhenReported() {
        // Poor position accuracy, but a precise speed: trusted.
        #expect(reading(GpsSample(speedMps: 10, accuracyMeters: 80, timestampMs: t0, speedAccuracyMps: 0.5), nowMs: t0).source == SpeedSource.gps)
        // Good position accuracy, but a vague speed: not trusted.
        #expect(reading(GpsSample(speedMps: 10, accuracyMeters: 5, timestampMs: t0, speedAccuracyMps: 4), nowMs: t0) == SpeedReading.none)
    }
    @Test func olderFeedTimestampIsNotANewSample() {
        var tracker = SpeedTracker()
        _ = tracker.update(vehicleMeters: 0.0, vehicleUpdateMs: t0, gps: nil, nowMs: t0)
        _ = tracker.update(vehicleMeters: 200.0, vehicleUpdateMs: t0 + 10_000, gps: nil, nowMs: t0 + 10_000) // 72 km/h
        // A full refresh repeats an older timestamp at a different position: ignored.
        let r = tracker.update(vehicleMeters: 150.0, vehicleUpdateMs: t0 + 8_000, gps: nil, nowMs: t0 + 11_000)
        #expect(abs((72.0) - (r.kmh!)) <= 0.01)
    }
}
