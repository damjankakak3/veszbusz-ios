import Foundation
import Testing
@testable import VeszBuszCore

/// Tests on a virtual clock run one at a time: under load the clock could move
/// before everything due has run.
@Suite(.serialized) enum TimedTests {}

/// Runs hours of tracking in milliseconds: time moves only when a test says so.
final class VirtualClock: @unchecked Sendable {
    private struct Sleeper {
        let id: UUID
        let wakeMs: Int
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var currentMs: Int
    private var sleepers: [Sleeper] = []
    private var cancelled: Set<UUID> = []

    init(_ start: Date = Date(epoch: 1_790_000_000)) { currentMs = start.epochMs }

    var nowMs: Int { lock.withLock { currentMs } }
    var now: Date { Date(epochMs: nowMs) }

    var clock: TrackerClock {
        TrackerClock(now: { self.now }, sleep: { try await self.sleep($0) })
    }

    private func sleep(_ milliseconds: Int) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let refused = lock.withLock {
                    if cancelled.remove(id) != nil { return true }
                    sleepers.append(Sleeper(id: id, wakeMs: currentMs + milliseconds, continuation: continuation))
                    return false
                }
                if refused { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else {
                    cancelled.insert(id)
                    return nil
                }
                return sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Lets everything that can run now do so.
    @MainActor func settle() async {
        for _ in 0..<5 {
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .microseconds(200))
        }
    }

    @MainActor func advance(seconds: Double) async {
        let target = nowMs + Int(seconds * 1000)
        while true {
            await settle()
            let due = lock.withLock { () -> [Sleeper]? in
                guard let next = sleepers.map(\.wakeMs).min(), next <= target else {
                    currentMs = target
                    return nil
                }
                currentMs = max(currentMs, next)
                let due = sleepers.filter { $0.wakeMs <= currentMs }
                sleepers.removeAll { $0.wakeMs <= currentMs }
                return due
            }
            guard let due else { break }
            for sleeper in due { sleeper.continuation.resume() }
        }
        await settle()
    }
}

@MainActor
final class FakePlatform: TrackingPlatform {
    var isInForeground = true
    var fix: Fix?
    private(set) var displays: [RideDisplay?] = []
    private(set) var highRate = false
    private(set) var alerts: [TrackingAlert] = []

    func currentFix() async -> Fix? { fix }
    func show(_ display: RideDisplay?) { displays.append(display) }
    func setHighRateLocation(_ enabled: Bool) { highRate = enabled }
    func alert(_ alert: TrackingAlert) { alerts.append(alert) }
    /// What iOS would say by itself, and when.
    private(set) var planned: (alert: TrackingAlert, at: Date)?
    func planAlert(_ alert: TrackingAlert, at date: Date) { planned = (alert, date) }
    func dropPlannedAlert() { planned = nil }
    func withdrawOffRoutineAlert() {}
    func withdrawStopAlerts() { alerts = [] }
}

/// Answers set by the test, by trip.
final class FakeRides: RideSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _journeys: [String: OnboardJourney] = [:]
    private var _vehicles: [String: TrackedVehicle] = [:]
    private var _onboard: [TrackedVehicle] = []
    private var _refresh: (@Sendable (OnboardJourney) async throws -> OnboardJourney)?
    private var _vehicleGate: (@Sendable (String) async -> Void)?

    var journeys: [String: OnboardJourney] {
        get { lock.withLock { _journeys } }
        set { lock.withLock { _journeys = newValue } }
    }
    var vehicles: [String: TrackedVehicle] {
        get { lock.withLock { _vehicles } }
        set { lock.withLock { _vehicles = newValue } }
    }
    var onboardVehicles: [TrackedVehicle] {
        get { lock.withLock { _onboard } }
        set { lock.withLock { _onboard = newValue } }
    }
    var onRefresh: (@Sendable (OnboardJourney) async throws -> OnboardJourney)? {
        get { lock.withLock { _refresh } }
        set { lock.withLock { _refresh = newValue } }
    }
    /// Runs before a vehicle lookup answers.
    var vehicleGate: (@Sendable (String) async -> Void)? {
        get { lock.withLock { _vehicleGate } }
        set { lock.withLock { _vehicleGate = newValue } }
    }

    func journey(
        tripId: String, vehicleId: String, requireVehicle: Bool, previous: OnboardJourney?, departure: Date?
    ) async throws -> OnboardJourney {
        if let previous { return try await refresh(previous) }
        guard let journey = journeys[tripId] else { throw APIError.http(404) }
        return journey
    }

    func refresh(_ journey: OnboardJourney) async throws -> OnboardJourney {
        if let onRefresh { return try await onRefresh(journey) }
        return journey
    }

    func vehicle(tripId: String) async throws -> TrackedVehicle? {
        await vehicleGate?(tripId)
        return vehicles[tripId]
    }

    func vehicles(near point: GeoPt, radius: Int) async throws -> [TrackedVehicle] { [] }
    func onboard(_ samples: [OnboardPositionSample]) async throws -> [TrackedVehicle] { onboardVehicles }
}

/// Opens once; everyone waiting goes on.
actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

func makeStop(_ id: String, _ lat: Double = 47.5, _ lon: Double = 19.0, name: String? = nil) -> TransitStop {
    TransitStop(id: id, name: name ?? id, lat: lat, lon: lon)
}

func makeJourney(
    _ tripId: String, route: TransitRoute, stops: [(TransitStop, Date)], current: Int = 0, vehicle: TrackedVehicle? = nil,
    sequences: [Int]? = nil
) -> OnboardJourney {
    OnboardJourney(
        vehicle: vehicle ?? TrackedVehicle(vehicleId: "ghost_\(tripId)", tripId: tripId, routeId: route.id, lat: 0, lon: 0),
        route: route, tripId: tripId,
        stops: stops.enumerated().map { index, call in
            JourneyStop(stop: call.0, sequence: sequences?[index] ?? index, scheduledArrival: call.1)
        },
        currentStopIndex: current
    )
}
