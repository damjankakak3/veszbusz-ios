import Foundation

public enum VehicleMatchConfidence: Sendable { case high, medium, low }

public struct VehicleMatchCandidate: Hashable, Sendable {
    public var vehicle: TrackedVehicle
    public var distanceMeters: Double
    public var score: Double
    public var confidence: VehicleMatchConfidence
}

public enum VehicleMatchDecisionReason: Sendable {
    case autoSelected, noCandidates, gpsAccuracyTooLow, ambiguous, lowConfidence
}

public struct VehicleMatchDecision: Hashable, Sendable {
    public var autoSelected: TrackedVehicle?
    public var candidates: [VehicleMatchCandidate]
    public var reason: VehicleMatchDecisionReason
}

/// Which nearby vehicle the rider is on, from position, freshness and heading.
public enum VehicleMatching {
    public static func rank(
        _ vehicles: [TrackedVehicle],
        lat: Double,
        lon: Double,
        accuracyMeters: Double,
        bearing: Double?,
        now: Date,
        maxAgeSeconds: Int,
        maxDistanceMeters: Double
    ) -> [VehicleMatchCandidate] {
        vehicles
            .filter { !$0.tripId.isEmpty && $0.lat != 0 && $0.lon != 0 }
            .filter { $0.hasFreshPosition(now: now, maxAgeSeconds: maxAgeSeconds) }
            .compactMap { vehicle in
                let distance = vehicle.distance(fromLat: lat, lon: lon)
                guard distance <= maxDistanceMeters else { return nil }
                let score = score(vehicle, distance: distance, accuracy: accuracyMeters, bearing: bearing)
                return VehicleMatchCandidate(
                    vehicle: vehicle,
                    distanceMeters: distance,
                    score: score,
                    confidence: confidence(score, distance: distance)
                )
            }
            .stableSorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.distanceMeters == b.distanceMeters ? nil : a.distanceMeters < b.distanceMeters
            }
    }

    public static func decide(
        _ candidates: [VehicleMatchCandidate],
        accuracyMeters: Double,
        maxAutoSelectAccuracyMeters: Double,
        ambiguityScoreGap: Double = 22
    ) -> VehicleMatchDecision {
        guard let best = candidates.first else {
            return VehicleMatchDecision(autoSelected: nil, candidates: [], reason: .noCandidates)
        }
        if accuracyMeters > maxAutoSelectAccuracyMeters {
            return VehicleMatchDecision(autoSelected: nil, candidates: candidates, reason: .gpsAccuracyTooLow)
        }
        if best.confidence != .high {
            return VehicleMatchDecision(autoSelected: nil, candidates: candidates, reason: .lowConfidence)
        }
        if let second = candidates[safe: 1], best.score - second.score < ambiguityScoreGap {
            return VehicleMatchDecision(autoSelected: nil, candidates: candidates, reason: .ambiguous)
        }
        return VehicleMatchDecision(autoSelected: best.vehicle, candidates: candidates, reason: .autoSelected)
    }

    private static func score(_ vehicle: TrackedVehicle, distance: Double, accuracy: Double, bearing: Double?) -> Double {
        var score = 100 - distance * 1.35 - max(0, accuracy - 8) * 1.4
        if vehicle.deviated { score -= 18 }
        if let bearing, vehicle.bearing != 0 {
            score += vehicle.hasSimilarBearing(bearing, tolerance: 35) ? 14 : -24
        }
        return score.clamped(to: 0...120)
    }

    private static func confidence(_ score: Double, distance: Double) -> VehicleMatchConfidence {
        if score >= 78 && distance <= 45 { return .high }
        if score >= 55 && distance <= 70 { return .medium }
        return .low
    }
}
