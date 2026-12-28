import Foundation
@testable import VeszBuszCore

/// A changed copy: `stop.with { $0.lat = 47.5 }`.
protocol Adjustable {}
extension Adjustable {
    func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
}

extension PresetStopRef: Adjustable {}
extension PresetLeg: Adjustable {}
extension CommutePreset: Adjustable {}
extension BranchStep: Adjustable {}
extension BranchResult: Adjustable {}
extension PresetEvaluation: Adjustable {}
extension RoutineTrackingState: Adjustable {}
extension TransitStop: Adjustable {}
extension TransitRoute: Adjustable {}
extension JourneyStop: Adjustable {}
extension OnboardJourney: Adjustable {}
extension TrackedVehicle: Adjustable {}
extension StopArrival: Adjustable {}
extension TripStopTime: Adjustable {}
extension ShareSnapshot: Adjustable {}
extension ShareLeg: Adjustable {}

extension Collection {
    /// The one element; anything else is a failed test.
    var only: Element {
        precondition(count == 1, "expected one element, got \(count)")
        return first!
    }
}

func date(_ iso: String) -> Date { Date(iso: iso)! }

extension RailVehicle: Adjustable {}
extension RailVehicle.Trip: Adjustable {}
extension RailTrip: Adjustable {}
