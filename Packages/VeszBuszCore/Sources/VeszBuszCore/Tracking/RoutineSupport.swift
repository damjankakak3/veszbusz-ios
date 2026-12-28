import Foundation
import Observation

/// Plans the way on from where the rider is.
public protocol RoutinePlanning: Sendable {
    func plan(_ preset: CommutePreset, now: Date, mode: RoutinePlanMode, incoming: TransferArrival?) async -> PresetEvaluation
}

extension PresetEvaluator: RoutinePlanning {
    public func plan(_ preset: CommutePreset, now: Date, mode: RoutinePlanMode, incoming: TransferArrival?) async -> PresetEvaluation {
        await evaluate(preset, now: now, planMode: mode, incomingTransfer: incoming)
    }
}

extension Database {
    /// The routine with stops saved without coordinates placed from the stop
    /// list. Without them a routine standing at the stop believes the rider is
    /// somewhere else.
    public func placingStops(_ preset: CommutePreset) -> CommutePreset {
        let legs = RoutineMatching.allLegs(preset)
        let missing = ([preset.startStop] + legs.flatMap { [$0.boardStop, $0.alightStop] })
            .filter { !$0.hasCoordinates }.map(\.stopId).distinct { $0 }
        guard !missing.isEmpty else { return preset }
        var known: [String: PresetStopRef] = [:]
        for id in missing {
            known[id] = RoutineMatching.coordinateLookupIds(id).lazy
                .compactMap { try? self.stop($0) }
                .first { $0.lat != 0 && $0.lon != 0 }
                .map { PresetStopRef(stopId: $0.id, name: $0.name, lat: $0.lat, lon: $0.lon) }
        }
        return RoutineMatching.withStopCoordinates(preset, known: known)
    }
}

/// A plan kept on the home screen for two hours.
public struct PinnedRoutine: Hashable, Sendable, Codable {
    public var presetId: String
    public var presetName: String
    public var evaluation: PresetEvaluation
    public var startOffsetMinutes: Int
    public var planMode: RoutinePlanMode
    public var pinnedAt: Date
    public var expiresAt: Date
}

@MainActor @Observable
public final class PinnedRoutineStore {
    public private(set) var active: PinnedRoutine?

    @ObservationIgnored private let store: any KeyValueStore
    @ObservationIgnored private let clock: TrackerClock
    @ObservationIgnored private var expiry: Task<Void, Never>?
    private static let key = "pinned_routine"
    private static let lifetime: TimeInterval = 2 * 3_600

    public init(store: any KeyValueStore, clock: TrackerClock = .system) {
        self.store = store
        self.clock = clock
        if let saved: PinnedRoutine = store.value(Self.key), saved.expiresAt > clock.now() { active = saved }
        scheduleExpiry()
    }

    public func pin(_ evaluation: PresetEvaluation, of preset: CommutePreset, startOffsetMinutes: Int, planMode: RoutinePlanMode) {
        let now = clock.now()
        set(PinnedRoutine(
            presetId: preset.id, presetName: preset.name, evaluation: evaluation, startOffsetMinutes: startOffsetMinutes,
            planMode: planMode, pinnedAt: now, expiresAt: now.addingTimeInterval(Self.lifetime)
        ))
        scheduleExpiry()
    }

    public func clear() {
        set(nil)
        expiry?.cancel()
    }

    /// Ignored when the plan was unpinned or replaced since `pinned` was read.
    @discardableResult
    public func update(_ pinned: PinnedRoutine, evaluation: PresetEvaluation) -> Bool {
        guard var current = active, current.presetId == pinned.presetId, current.pinnedAt == pinned.pinnedAt else { return false }
        current.evaluation = evaluation
        set(current)
        return true
    }

    private func set(_ pinned: PinnedRoutine?) {
        active = pinned
        store.setValue(Self.key, pinned)
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let active else { return }
        expiry = Task { [weak self, clock] in
            guard (try? await clock.sleep((active.expiresAt.epochMs - clock.nowMs).atLeast(0))) != nil else { return }
            if self?.active?.pinnedAt == active.pinnedAt { self?.clear() }
        }
    }
}
