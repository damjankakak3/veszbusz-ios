import Foundation

/// Everything the journey view shows, derived from one journey snapshot.
public struct JourneyMetrics: Hashable, Sendable {
    /// Next stop, or the current one while the vehicle stands in it.
    public var nextStopName: String?
    public var isStopped: Bool
    /// The feed has the vehicle at `nextStopName`, whether or not it stands still.
    public var isAtStop: Bool
    public var isNextDestination: Bool
    /// The vehicle has gone past the picked stop.
    public var isPastDestination: Bool = false
    public var minutesToNextStop: Int?
    public var metersToNextStop: Double?
    public var destinationName: String
    /// No destination picked, the terminus stands in.
    public var destinationIsTerminus: Bool
    public var destinationIndex: Int
    public var metersRemaining: Double?
    public var arrival: Date
    public var delayMinutes: Int
    public var speed: SpeedReading
    public var elapsedMinutes: Int?
    /// 0...1 from the first stop to the destination.
    public var progress: Double
    /// Strip position of stops 0...destinationIndex.
    public var stopFractions: [Double]
    /// Stops at or behind the vehicle.
    public var passedStopCount: Int

    private static let stoppedKmh = 3.0
    private static let atStopMeters = 60.0
    private static let passedSlackMeters = 15.0
    /// A long train, or one whose position lags, is still at the stop its feed names.
    private static let reportedStopMeters = 300.0
    /// As far as one gets in a minute at best.
    private static func bestMetersAMinute(_ type: RouteType) -> Double { type == .rail ? 2_000 : 900 }

    public static func compute(
        journey: OnboardJourney,
        geometry: RouteGeometry?,
        vehicleMeters: Double?,
        speed: SpeedReading,
        sessionStartedAt: Date?,
        now: Date
    ) -> JourneyMetrics? {
        guard !journey.stops.isEmpty else { return nil }
        let lastIndex = journey.stops.lastIndex
        let destIndex = (journey.destinationStopIndex ?? lastIndex).clamped(to: 0...lastIndex)
        let dest = journey.stops[destIndex]
        // The position on the line decides which stops are behind, so the
        // panel, the strip and the map agree.
        var current = journey.currentStopIndex.clamped(to: 0...destIndex)
        var atStop: Int?
        if let stopMeters = geometry?.stopMeters, let vehicleMeters {
            current = (stopMeters.lastIndex(where: { $0 <= vehicleMeters + passedSlackMeters }) ?? 0).clamped(to: 0...destIndex)
            // Standing at the last passed stop, or just short of the next one.
            atStop = [current, min(current + 1, destIndex)]
                .map { ($0, abs(vehicleMeters - stopMeters[$0])) }
                .filter { $0.1 <= atStopMeters }
                .firstMin { $0.1 }?.0
        }
        let stopped = atStop != nil && (speed.kmh.map { $0 < stoppedKmh } ?? false)
        let nextIndex = stopped ? (atStop ?? current) : min(current + 1, destIndex)
        let next = journey.stops[nextIndex]

        func meters(to index: Int) -> Double? {
            guard let geometry, let vehicleMeters else { return nil }
            return (geometry.stopMeters[index] - vehicleMeters).atLeast(0)
        }
        let atReported = !journey.scheduleOnly && !journey.isUnderway && nextIndex == journey.currentStopIndex
            && (meters(to: nextIndex) ?? 0) <= reportedStopMeters
        // A prediction that ran out says nothing about the way that is still left.
        let least = meters(to: nextIndex).map { ($0 / bestMetersAMinute(journey.route.type)).roundedInt } ?? 0
        // The estimate is from before the stop, only the phone knows better there.
        let speed = atReported && speed.source == .estimated ? .none : speed
        let delay = dest.predictedArrival.map {
            VeszBuszCore.delayMinutes(seconds: $0.epochSeconds - dest.scheduledArrival.epochSeconds)
        } ?? 0
        let strip = strip(geometry: geometry, vehicleMeters: vehicleMeters, current: current, destIndex: destIndex)
        return JourneyMetrics(
            nextStopName: next.stop.name,
            isStopped: stopped,
            isAtStop: stopped || atReported,
            isNextDestination: nextIndex == destIndex,
            isPastDestination: journey.destinationStopIndex.map { journey.currentStopIndex > $0 } ?? false,
            minutesToNextStop: (Double(next.effectiveArrival.epochSeconds - now.epochSeconds) / 60).roundedInt.atLeast(least),
            metersToNextStop: meters(to: nextIndex),
            destinationName: dest.stop.name,
            destinationIsTerminus: journey.destinationStopIndex == nil,
            destinationIndex: destIndex,
            metersRemaining: meters(to: destIndex),
            arrival: dest.effectiveArrival,
            delayMinutes: delay,
            speed: speed,
            elapsedMinutes: sessionStartedAt.map { Int(now.timeIntervalSince($0) / 60).atLeast(0) },
            progress: strip.progress,
            stopFractions: strip.fractions,
            passedStopCount: current + 1
        )
    }

    private static func strip(
        geometry: RouteGeometry?, vehicleMeters: Double?, current: Int, destIndex: Int
    ) -> (progress: Double, fractions: [Double]) {
        if destIndex == 0 { return (1, [0]) }
        if let geometry {
            let start = geometry.stopMeters[0]
            let span = geometry.stopMeters[destIndex] - start
            if span > 0 {
                let fractions = (0...destIndex).map { ((geometry.stopMeters[$0] - start) / span).clamped(to: 0...1) }
                let position = vehicleMeters ?? geometry.stopMeters[current]
                return (((position - start) / span).clamped(to: 0...1), fractions)
            }
        }
        return (Double(current) / Double(destIndex), (0...destIndex).map { Double($0) / Double(destIndex) })
    }
}
