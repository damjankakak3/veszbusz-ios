import Foundation

public struct PhoneFix: Hashable, Sendable {
    public var point: GeoPt
    public var accuracyMeters: Double?
    public var speedMps: Double?
    public var ageMs: Int

    public init(point: GeoPt, accuracyMeters: Double? = nil, speedMps: Double? = nil, ageMs: Int) {
        self.point = point
        self.accuracyMeters = accuracyMeters
        self.speedMps = speedMps
        self.ageMs = ageMs
    }
}

public enum PositionSource: Sendable { case feed, phone }

public struct VehiclePosition: Hashable, Sendable {
    /// Shown position along the line; never decreases.
    public var meters: Double
    public var source: PositionSource
    /// The feed's own position, for speed estimation.
    public var feedMeters: Double?
}

/// Vehicle position for the journey view.
///
/// The feed lags by 10 to 30 seconds. Once the phone is seen moving with the
/// vehicle, a fresh fix on the line takes over. Someone waiting at a stop never
/// qualifies, and a rider who gets off drops out when the feed runs ahead.
public struct VehiclePositionTracker: Sendable {
    private var geometry: RouteGeometry?
    private var lastFeed: Double?
    private var lastShown: Double?
    private var riding = false

    private static let fixMaxAgeMs = 10_000
    private static let fixMaxAccuracy = 30.0
    /// A rider's phone sits on the line; allow for GPS error and wide streets.
    private static let fixMaxOffset = 40.0
    private static let boardGap = 250.0
    private static let boardSpeed = 3.0
    private static let leaveAhead = 400.0
    /// More than a lagging feed can explain.
    private static let leaveGap = 2_000.0

    public init() {}

    public mutating func update(geometry: RouteGeometry, journey: OnboardJourney, fix: PhoneFix?) -> VehiclePosition? {
        if geometry !== self.geometry {
            self = VehiclePositionTracker()
            self.geometry = geometry
        }
        let feed = geometry.vehicleMeters(journey, previous: lastFeed)
        if let feed { lastFeed = feed }

        var phone: Double?
        if let fix, fix.ageMs <= Self.fixMaxAgeMs,
           (fix.accuracyMeters ?? .greatestFiniteMagnitude) <= Self.fixMaxAccuracy,
           let near = lastShown ?? feed {
            phone = geometry.snapNear(fix.point, near: near, maxOffsetMeters: Self.fixMaxOffset)
        }
        if let phone, let feed {
            if !riding && abs(phone - feed) <= Self.boardGap && (fix?.speedMps ?? 0) >= Self.boardSpeed { riding = true }
            if riding && (feed - phone > Self.leaveAhead || abs(phone - feed) > Self.leaveGap) { riding = false }
        }

        let usePhone = riding && phone != nil
        guard let target = (usePhone ? phone : feed) ?? lastShown else { return nil }
        // Switching back to a lagging feed must not pull the vehicle backwards.
        let shown = max(lastShown ?? target, target)
        lastShown = shown
        return VehiclePosition(meters: shown, source: usePhone ? .phone : .feed, feedMeters: feed)
    }
}
