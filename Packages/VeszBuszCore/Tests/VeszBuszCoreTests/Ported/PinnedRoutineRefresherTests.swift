import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = Date(epoch: 1_800_000_000)
private let start = PresetStopRef(stopId: "start", name: "Start")
private let transfer = PresetStopRef(stopId: "transfer", name: "Transfer")
private let end = PresetStopRef(stopId: "end", name: "End")
private func at(_ minutes: Int) -> Date {
    Date(epoch: t0.epochSeconds + minutes * 60)
}
private func evaluation() -> PresetEvaluation{
    let first = BranchStep(
        legId: "leg-1",
        boardStop: start,
        alightStop: transfer,
        routeShortName: "11A",
        routeId: "route-1",
        routeColor: nil,
        headsign: "Transfer felé",
        tripId: "trip-1",
        departure: at(5),
        arrival: at(20),
        waitSecondsBefore: 5 * 60,
        live: true,
        tight: false,
        stopCount: 6
    )
    let second = BranchStep(
        legId: "leg-2",
        boardStop: transfer,
        alightStop: end,
        routeShortName: "H5",
        routeId: "route-2",
        routeColor: nil,
        headsign: "End felé",
        tripId: "trip-2",
        departure: at(23),
        arrival: at(35),
        waitSecondsBefore: 3 * 60,
        live: true,
        tight: false,
        stopCount: 4
    )
    return PresetEvaluation(
        presetId: "preset",
        evaluatedAt: t0,
        startAt: t0,
        branches: [
            BranchResult(
                id: "leg-1:trip-1|leg-2:trip-2",
                steps: [first, second],
                legPath: ["leg-1", "leg-2"],
                departure: first.departure,
                arrival: second.arrival,
                totalWaitSeconds: second.waitSecondsBefore,
                transferCount: 1,
                live: true,
                hasTightTransfer: false,
                fallbackArrival: nil,
                riskAdjustedArrival: second.arrival
            )
        ],
        failures: []
    )
}
private func stopTime(_ stop: PresetStopRef, _ scheduled: Int, predictedMinute: Int? = nil) -> TripStopTime {
    TripStopTime(
        stopId: stop.stopId, stopSequence: 0, scheduled: at(scheduled), predicted: predictedMinute.map { at($0) },
        scheduledDeparture: at(scheduled), predictedDeparture: predictedMinute.map { at($0) }, name: stop.name
    )
}

private actor FakeSource: PresetDataSource {
    private let fresh: [String: Result<[TripStopTime], any Error>]
    var calls: [String: Int] = [:]

    init(_ fresh: [String: Result<[TripStopTime], any Error>]) { self.fresh = fresh }

    func arrivals(at stop: PresetStopRef, minutesAhead: Int, force: Bool) -> [StopArrival] { [] }

    func tripStopTimes(tripId: String, departureAt: Date, force: Bool) throws -> [TripStopTime] {
        #expect(force)
        calls[tripId, default: 0] += 1
        return try fresh[tripId]!.get()
    }
}

@Suite struct PinnedRoutineRefresherTests {
    @Test func fallbackDoesNotPromiseArrivalWhenItsReplacementVehicleIsMissed() async throws {
        let original = evaluation()
        let base = original.best!
        let alternative = base.with { $0.id = "alternative"; $0.steps = [
                base.steps[0].with { $0.tripId = "slow-first" },
                base.steps[1].with { $0.tripId = "later-second"; $0.departure = at(24); $0.arrival = at(36) }
            ]; $0.departure = at(6); $0.arrival = at(36) }
        let source = FakeSource(
            [
                "trip-1": .success(
                    [stopTime(start, 5), stopTime(transfer, 22)]
                ),
                "trip-2": .success(
                    [stopTime(transfer, 23), stopTime(end, 35)]
                ),
                "slow-first": .success(
                    [stopTime(start, 6), stopTime(transfer, 26)]
                ),
                "later-second": .success(
                    [stopTime(transfer, 24), stopTime(end, 36)]
                )
            ]
        )

        let result = try await PinnedRoutineRefresher(source: source).refresh(
            original.with { $0.branches = [base, alternative] }, now: t0
        )

        #expect(result.branches[1].steps[1].missedConnection)
        #expect(result.best!.fallbackArrival == nil)
    }
    @Test func fallbackDoesNotPromiseArrivalThroughAMissedLaterConnection() async throws {
        let original = evaluation()
        let thirdStop = PresetStopRef(stopId: "third", name: "Third")
        let base = original.best!
        let third = base.steps[1].with { $0.legId = "leg-3"; $0.tripId = "trip-3"; $0.boardStop = end; $0.alightStop = thirdStop; $0.departure = at(38); $0.arrival = at(50) }
        let main = base.with { $0.steps = base.steps + [third]; $0.legPath = base.legPath + ["leg-3"]; $0.arrival = at(50) }
        let alternative = main.with { $0.id = "alternative"; $0.steps = [
                main.steps[0],
                main.steps[1].with { $0.tripId = "alt-2" },
                third.with { $0.tripId = "alt-3" }
            ] }
        let source = FakeSource(
            [
                "trip-1": .success(
                    [stopTime(start, 6), stopTime(transfer, 22)]
                ),
                "trip-2": .success(
                    [stopTime(transfer, 23), stopTime(end, 35)]
                ),
                "trip-3": .success(
                    [stopTime(end, 38), stopTime(thirdStop, 50)]
                ),
                "alt-2": .success(
                    [stopTime(transfer, 24), stopTime(end, 45)]
                ),
                "alt-3": .success(
                    [stopTime(end, 43), stopTime(thirdStop, 55)]
                )
            ]
        )

        let result = try await PinnedRoutineRefresher(source: source).refresh(
            original.with { $0.branches = [main, alternative] }, now: t0
        )

        #expect(result.branches[1].hasMissedConnection)
        #expect(result.best!.fallbackArrival == nil)
    }
    @Test func refreshKeepsExactTripsAndMarksAConnectionMissedAfterDelay() async throws {
        let original = evaluation()
        let source = FakeSource(
            [
                "trip-1": .success(
                    [
                        stopTime(start, 6, predictedMinute: 6),
                        stopTime(transfer, 20, predictedMinute: 25)
                    ]
                ),
                "trip-2": .success(
                    [
                        stopTime(transfer, 23, predictedMinute: 23),
                        stopTime(end, 35, predictedMinute: 40)
                    ]
                )
            ]
        )

        let refreshed = try await PinnedRoutineRefresher(source: source).refresh(original, now: t0)

        #expect(refreshed.branches.map { $0.id } == original.branches.map { $0.id })
        #expect(refreshed.best!.steps.map { $0.tripId } == ["trip-1", "trip-2"])
        #expect(refreshed.best!.steps[0].arrival == at(25))
        #expect(refreshed.best!.steps[1].departure == at(23))
        #expect(refreshed.best!.steps[1].missedConnection)
        #expect(refreshed.best!.hasMissedConnection)
        #expect(refreshed.best!.steps[1].waitSecondsBefore == 0)
        #expect(!(refreshed.dataUnavailable))
    }
    @Test func oneFailedExactTripFailsTheWholeRefresh() async throws {
        let original = evaluation()
        let source = FakeSource(
            [
                "trip-1": .success(
                    [stopTime(start, 6), stopTime(transfer, 21)]
                ),
                "trip-2": .failure(PresetDataError(message: "HTTP 503"))
            ]
        )

        await #expect(throws: (any Error).self) { try await PinnedRoutineRefresher(source: source).refresh(original, now: t0) }
        #expect(evaluation() == original)
    }
    @Test func emptyExactTripDataFailsInsteadOfReplacingTimesWithBlanks() async throws {
        let source = FakeSource(
            [
                "trip-1": .success([]),
                "trip-2": .success([stopTime(transfer, 23), stopTime(end, 35)])
            ]
        )

        await #expect(throws: (any Error).self) { try await PinnedRoutineRefresher(source: source).refresh(evaluation(), now: t0) }
    }
    @Test func missingBoardStopFailsTheCompleteRefresh() async throws {
        let source = FakeSource(
            [
                "trip-1": .success([stopTime(end, 6), stopTime(transfer, 20)]),
                "trip-2": .success([stopTime(transfer, 23), stopTime(end, 35)])
            ]
        )

        let error = await #expect(throws: PinnedRoutineRefreshError.self) {
            try await PinnedRoutineRefresher(source: source).refresh(evaluation(), now: t0)
        }
        #expect(error?.message.contains("indulási megálló") == true)
    }
    @Test func missingAlightStopFailsTheCompleteRefresh() async throws {
        let source = FakeSource(
            [
                "trip-1": .success([stopTime(start, 6), stopTime(end, 20)]),
                "trip-2": .success([stopTime(transfer, 23), stopTime(end, 35)])
            ]
        )

        let error = await #expect(throws: PinnedRoutineRefreshError.self) {
            try await PinnedRoutineRefresher(source: source).refresh(evaluation(), now: t0)
        }
        #expect(error?.message.contains("érkezési megálló") == true)
    }
    @Test func nonsensicalReversedTimesFailTheCompleteRefresh() async throws {
        let source = FakeSource(
            [
                "trip-1": .success([stopTime(start, 20), stopTime(transfer, 6)]),
                "trip-2": .success([stopTime(transfer, 23), stopTime(end, 35)])
            ]
        )

        let error = await #expect(throws: PinnedRoutineRefreshError.self) {
            try await PinnedRoutineRefresher(source: source).refresh(evaluation(), now: t0)
        }
        #expect(error?.message.contains("hibás indulási") == true)
    }
    @Test func scheduledDataRemainsValidAndExactTwoMinuteTransferIsNotTight() async throws {
        let source = FakeSource(
            [
                "trip-1": .success([stopTime(start, 6), stopTime(transfer, 21)]),
                "trip-2": .success([stopTime(transfer, 23), stopTime(end, 35)])
            ]
        )

        let refreshed = try await PinnedRoutineRefresher(source: source).refresh(evaluation(), now: t0)

        #expect(!(refreshed.best!.live))
        #expect(refreshed.best!.steps[1].waitSecondsBefore == 120)
        #expect(!(refreshed.best!.steps[1].tight))
        #expect(!(refreshed.best!.steps[1].missedConnection))
    }
    @Test func sameExactTripUsedBySplitLegsIsFetchedOnlyOnce() async throws {
        let original = evaluation()
        let first = original.best!.steps[0]
        let second = original.best!.steps[1].with { $0.tripId = first.tripId }
        let splitTripEvaluation = original.with { $0.branches = [
                original.best!.with { $0.id = "same-trip"; $0.steps = [first, second] }
            ] }
        let source = FakeSource(
            [
                "trip-1": .success(
                    [stopTime(start, 6), stopTime(transfer, 21), stopTime(end, 35)]
                )
            ]
        )

        let refreshed = try await PinnedRoutineRefresher(source: source).refresh(splitTripEvaluation, now: t0)

        #expect(await source.calls["trip-1"] == 1)
        #expect(refreshed.best!.steps.map { $0.tripId } == ["trip-1", "trip-1"])
    }
    @Test func cancellationStaysACancellation() async throws {
        let source = FakeSource([
            "trip-1": .failure(CancellationError()), "trip-2": .success([stopTime(transfer, 23), stopTime(end, 35)]),
        ])
        await #expect(throws: CancellationError.self) {
            try await PinnedRoutineRefresher(source: source).refresh(evaluation(), now: t0)
        }
    }
    @Test func pinnedRefreshMarksAWalkingConnectionMissedEvenBeforeDeparture() async throws {
        let alight = transfer.with { $0.lat = 47.5; $0.lon = 19.1 }
        let board = PresetStopRef(stopId: "other-platform", name: "Other platform", lat: 47.50315, lon: 19.1)
        let original = evaluation()
        let branch = original.best!
        let walking = original.with { $0.branches = [branch.with { $0.steps = [
            branch.steps[0].with { $0.alightStop = alight },
            branch.steps[1].with { $0.boardStop = board }
        ] }] }
        let source = FakeSource([
            "trip-1": .success([stopTime(start, 5), stopTime(alight, 20)]),
            "trip-2": .success([stopTime(board, 21), stopTime(end, 35)])
        ])
        let result = try await PinnedRoutineRefresher(source: source).refresh(walking, now: t0)
        #expect(result.best!.steps[1].missedConnection)
    }
}
