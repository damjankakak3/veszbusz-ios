import Foundation
import Observation
import VeszBuszCore

/// Which way vehicles leave from the stops on screen. Rows ask one by one, and the server hears it as one question.
@MainActor @Observable
final class StopHeadings {
    static let shared = StopHeadings()

    private(set) var known: [String: [String]] = [:]
    @ObservationIgnored private var stops: StopRepository?
    @ObservationIgnored private var asked: [String: Date] = [:]
    @ObservationIgnored private var waiting: [TransitStop] = []

    private init() {}

    func start(_ stops: StopRepository) {
        self.stops = stops
        known = stops.savedHeadings
    }

    /// Not at every refresh: the order would change under the reader's eyes.
    private func isDue(_ id: String) -> Bool { asked[id].map { Date().timeIntervalSince($0) > 1_800 } ?? true }

    /// Where the departures are on screen, they tell the direction as well.
    func learn(_ board: DepartureBoard, at id: String) {
        guard let stops, isDue(id) || known[id] == nil, let found = stops.headings(id, from: board) else { return }
        asked[id] = Date()
        if known[id] != found { known[id] = found }
    }

    func want(_ stop: TransitStop) {
        // The night's directions are not the day's.
        guard let stops, !isScheduledV2StopId(stop.id), isDue(stop.id) else { return }
        asked[stop.id] = Date()
        waiting.append(stop)
        guard waiting.count == 1 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            let batch = waiting
            waiting = []
            do {
                let found = try await stops.headings(batch)
                if !found.isEmpty { known.merge(found) { $1 } }
            } catch {
                for stop in batch { asked[stop.id] = nil }
            }
        }
    }
}
