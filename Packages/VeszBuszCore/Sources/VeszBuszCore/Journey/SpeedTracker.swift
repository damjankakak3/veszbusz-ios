import Foundation

public enum SpeedSource: Sendable { case gps, estimated, none }

public struct SpeedReading: Hashable, Sendable {
    public var kmh: Double?
    public var source: SpeedSource

    public static let none = SpeedReading(kmh: nil, source: .none)
}

/// A phone fix, reduced to what speed selection needs.
public struct GpsSample: Hashable, Sendable {
    public var speedMps: Double?
    public var accuracyMeters: Double?
    public var timestampMs: Int
    public var speedAccuracyMps: Double? = nil

    public init(speedMps: Double? = nil, accuracyMeters: Double? = nil, timestampMs: Int, speedAccuracyMps: Double? = nil) {
        self.speedMps = speedMps
        self.accuracyMeters = accuracyMeters
        self.timestampMs = timestampMs
        self.speedAccuracyMps = speedAccuracyMps
    }
}

/// Picks the best speed source and smooths it. The rider is on the vehicle, so
/// a fresh and accurate phone speed is the vehicle's speed; otherwise it comes
/// from the vehicle's own movement between two feed updates. Only new samples
/// enter the average, so a 1 s tick re-reading the same fix doesn't flatten it.
public struct SpeedTracker: Sendable {
    private var window = 3
    private var lastVehicleMeters: Double?
    private var lastVehicleUpdateMs: Int?
    private var estimatedKmh: Double?
    private var recent: [Double] = []
    private var lastSource = SpeedSource.none
    private var lastSampleId: Int?
    private var lastReading = SpeedReading.none

    private static let gpsMaxAgeMs = 10_000
    private static let gpsMaxAccuracy = 50.0
    private static let gpsMaxSpeedAccuracy = 2.5
    private static let estimateSeconds = 5.0...60.0
    private static let estimateTtlMs = 90_000

    public init() {}

    /// The feed can be late with a place and then catch up at once: anything above `fastestKmh` is such a jump, and no speed.
    public mutating func update(
        vehicleMeters: Double?, vehicleUpdateMs: Int?, gps: GpsSample?, nowMs: Int, fastestKmh: Double = 110
    ) -> SpeedReading {
        // Refreshes can disagree on the timestamp; an older one is not a new sample.
        if let vehicleMeters, let vehicleUpdateMs, vehicleUpdateMs > (lastVehicleUpdateMs ?? .min) {
            if let previousMeters = lastVehicleMeters, let previousMs = lastVehicleUpdateMs {
                let seconds = Double(vehicleUpdateMs - previousMs) / 1000
                let kmh = (vehicleMeters - previousMeters) / seconds * 3.6
                estimatedKmh = Self.estimateSeconds.contains(seconds) && (0...fastestKmh).contains(kmh) ? kmh : nil
            }
            lastVehicleMeters = vehicleMeters
            lastVehicleUpdateMs = vehicleUpdateMs
        }
        let estimateAlive = lastVehicleUpdateMs.map { nowMs - $0 <= Self.estimateTtlMs } ?? false

        let raw: Double, source: SpeedSource, sampleId: Int?
        if let gps, nowMs - gps.timestampMs <= Self.gpsMaxAgeMs, let speed = gps.speedMps, Self.trusts(gps) {
            (raw, source, sampleId) = (speed * 3.6, .gps, gps.timestampMs)
        } else if estimateAlive, let estimatedKmh {
            (raw, source, sampleId) = (estimatedKmh, .estimated, lastVehicleUpdateMs)
        } else {
            recent = []
            lastSource = .none
            lastSampleId = nil
            lastReading = .none
            return lastReading
        }
        if source == lastSource && sampleId == lastSampleId { return lastReading }
        if source != lastSource { recent = [] }
        lastSource = source
        lastSampleId = sampleId
        recent.append(raw)
        recent = recent.suffix(window)
        lastReading = SpeedReading(kmh: recent.reduce(0, +) / Double(recent.count), source: source)
        return lastReading
    }

    /// Judged by the speed's own accuracy when reported, else by the position's.
    private static func trusts(_ gps: GpsSample) -> Bool {
        if let accuracy = gps.speedAccuracyMps { return accuracy <= gpsMaxSpeedAccuracy }
        return (gps.accuracyMeters ?? .greatestFiniteMagnitude) <= gpsMaxAccuracy
    }
}
