import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = Date(epoch: 1_789_200_000)
private func at(_ minutes: Int) -> Date {
    Date(epoch: t0.epochSeconds + minutes * 60)
}

// ── fixtures ─────────────────────────────────────────────────────────
private func stop(_ id: String) -> PresetStopRef {
    PresetStopRef(stopId: id, name: id)
}
private func departure(_ tripId: String, _ route: String, _ minutes: Int, live: Bool = true) -> StopArrival {
    StopArrival(
    tripId: tripId,
    routeId: "BKK_\(route)",
    routeShortName: route,
    headsign: "\(route) felé",
    scheduledArrival: at(minutes),
    predictedArrival: live ? at(minutes) : nil
)
}
private func trip(_ stops: (String, Int)...) -> [TripStopTime] {
    stops.enumerated().map { index, stop in
        TripStopTime(stopId: stop.0, stopSequence: index + 1, scheduled: at(stop.1), predicted: at(stop.1))
    }
}
private func scheduledTrip(_ stops: (String, Int)...) -> [TripStopTime] {
    stops.enumerated().map { index, stop in
        TripStopTime(stopId: stop.0, stopSequence: index + 1, scheduled: at(stop.1), predicted: nil)
    }
}

/// Serves fixed departures and trips, and counts how often it is asked.
private actor FakeSource: PresetDataSource {
    let departures: [String: [StopArrival]]
    let trips: [String: [TripStopTime]]
    /// Only seen when asking three hours ahead.
    let longWindowOnly: [String: [StopArrival]]
    var arrivalCalls = 0
    var tripCalls = 0

    init(departures: [String: [StopArrival]], trips: [String: [TripStopTime]], longWindowOnly: [String: [StopArrival]] = [:]) {
        self.departures = departures
        self.trips = trips
        self.longWindowOnly = longWindowOnly
    }

    func arrivals(at stop: PresetStopRef, minutesAhead: Int, force: Bool) -> [StopArrival] {
        arrivalCalls += 1
        return (departures[stop.stopId] ?? []) + (minutesAhead >= 180 ? longWindowOnly[stop.stopId] ?? [] : [])
    }

    func tripStopTimes(tripId: String, departureAt: Date, force: Bool) -> [TripStopTime] {
        tripCalls += 1
        return trips[tripId] ?? []
    }
}
private func preset(_ legs: PresetLeg...) -> CommutePreset {
    CommutePreset(
    id: "p1",
    name: "Haza",
    startStop: legs.first!.boardStop,
    legs: legs
)
}
private func leg(_ id: String, _ board: String, _ alight: String, _ routes: [String], next: [PresetLeg] = []) -> PresetLeg {
    PresetLeg(
    id: id,
    boardStop: stop(board),
    alightStop: stop(alight),
    allowedRoutes: routes.map { PresetRouteRef(shortName: $0, routeId: "BKK_\($0)") },
    next: next
)
}

/// Counts how many requests run at the same time.
private actor SlowSource: PresetDataSource {
    let inner: FakeSource
    private var running = 0
    var mostAtOnce = 0

    init(_ inner: FakeSource) { self.inner = inner }

    private func pause() async throws {
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        try await Task.sleep(for: .milliseconds(40))
        running -= 1
    }

    func arrivals(at stop: PresetStopRef, minutesAhead: Int, force: Bool) async throws -> [StopArrival] {
        try await pause()
        return await inner.arrivals(at: stop, minutesAhead: minutesAhead, force: force)
    }

    func tripStopTimes(tripId: String, departureAt: Date, force: Bool) async throws -> [TripStopTime] {
        try await pause()
        return await inner.tripStopTimes(tripId: tripId, departureAt: departureAt, force: force)
    }
}

private struct FailingAt: PresetDataSource {
    let stopId: String
    let inner: FakeSource

    init(stopId: String, _ inner: FakeSource) {
        self.stopId = stopId
        self.inner = inner
    }

    func arrivals(at stop: PresetStopRef, minutesAhead: Int, force: Bool) async throws -> [StopArrival] {
        if stop.stopId == stopId { throw URLError(.notConnectedToInternet) }
        return await inner.arrivals(at: stop, minutesAhead: minutesAhead, force: force)
    }

    func tripStopTimes(tripId: String, departureAt: Date, force: Bool) async throws -> [TripStopTime] {
        await inner.tripStopTimes(tripId: tripId, departureAt: departureAt, force: force)
    }
}

/// Collects progress reports from any thread.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PresetLoadProgress] = []
    var all: [PresetLoadProgress] { lock.withLock { items } }
    func add(_ item: PresetLoadProgress) { lock.withLock { items.append(item) } }
}

@Suite struct PresetEvaluatorTests {
    @Test func twoAcceptableRoutesTheOneArrivingSoonerWins() async throws {
        let source = FakeSource(
            departures: [
                "INDULO": [
                    departure("t25", "25", 4),
                    departure("t71", "71", 2)
                ]
            ],
            trips: [
                // The 71 leaves earlier but crawls; the 25 still gets there first.
                "t71": trip(("INDULO", 2), ("ERKEZO", 30)),
                "t25": trip(("INDULO", 4), ("ERKEZO", 20))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "INDULO", "ERKEZO", ["25", "71"])),
            now: t0
        )

        // The 71 leaves two minutes sooner and arrives ten minutes later with
        // no upside at all - $0 is not an option, so $0 is not listed.
        #expect(result.branches.map { $0.routeChain.only } == ["25"])
        #expect(result.best!.arrival == at(20))
        // Single ride: the four minutes until $0 shows up are lead time, not
        // waiting at a transfer.
        #expect(result.best!.totalWaitSeconds == 0)
    }

    // ── 2. the later bus wins because $0 catches the rare connection ─────
    @Test func laterDepartureWinsWhenItCatchesTheRareConnection() async throws {
        let volan = [departure("v44", "44", 40, live: false)]
        let source = FakeSource(
            departures: [
                "KEZDO": [
                    departure("b33", "33", 2),
                    departure("b22", "22", 10)
                ],
                "KOZEP": volan
            ],
            trips: [
                "b33": trip(("KEZDO", 2), ("KOZEP", 12)),
                "b22": trip(("KEZDO", 10), ("KOZEP", 22)),
                // One Volán an hour: both buses catch the same 18:40 departure.
                "v44": scheduledTrip(("KOZEP", 40), ("FALU", 55))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(
                leg(
                    "l1", "KEZDO", "KOZEP", ["33", "22"],
                    next: [leg("l2", "KOZEP", "FALU", ["44"])]
                )
            ),
            now: t0
        )

        // Both reach 18:55 on the same Volán. The 33 gets there at 18:12 and
        // stands around for 28 minutes; the 22 arrives 18:22 and waits 18. Same
        // outcome, less standing around - and you can leave 8 minutes later.
        #expect(result.best!.routeChain == ["22", "44"])
        #expect(result.branches.allSatisfy { $0.arrival == at(55) })
        #expect(result.failures.isEmpty)
    }
    @Test func branchThatMissesTheRareConnectionLosesToTheOneThatCatchesIt() async throws {
        let source = FakeSource(
            departures: [
                "KEZDO": [
                    departure("b33", "33", 2),
                    departure("b22", "22", 6)
                ],
                "KOZEP": [
                    departure("v44a", "44", 20, live: false),
                    departure("v44b", "44", 80, live: false)
                ]
            ],
            trips: [
                // The 33 is slow and reaches Közép at 18:22 - two minutes after
                // the hourly Volán left.
                "b33": trip(("KEZDO", 2), ("KOZEP", 22)),
                "b22": trip(("KEZDO", 6), ("KOZEP", 18)),
                "v44a": scheduledTrip(("KOZEP", 20), ("FALU", 35)),
                "v44b": scheduledTrip(("KOZEP", 80), ("FALU", 95))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(
                leg(
                    "l1", "KEZDO", "KOZEP", ["33", "22"],
                    next: [leg("l2", "KOZEP", "FALU", ["44"])]
                )
            ),
            now: t0
        )

        #expect(result.best!.routeChain == ["22", "44"])
        #expect(result.best!.arrival == at(35))
    }

    // ── 3. tight transfer ────────────────────────────────────────────────
    @Test func tightTransferIsOfferedButMarkedAndDiscountedByItsFallback() async throws {
        let source = FakeSource(
            departures: [
                "A": [departure("fast", "1", 0), departure("safe", "2", 1)],
                "B": [departure("c1", "9", 10), departure("c2", "9", 40)]
            ],
            trips: [
                "fast": trip(("A", 0), ("B", 9)),   // 1 minute: spare - tight
                "safe": trip(("A", 1), ("B", 5)),   // 5 minutes: spare
                "c1": trip(("B", 10), ("C", 25)),
                "c2": trip(("B", 40), ("C", 55))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1", "2"], next: [leg("l2", "B", "C", ["9"])])),
            now: t0
        )

        let tight = result.branches.first { $0.steps.first!.routeShortName == "1" }!
        #expect(tight.hasTightTransfer)
        #expect(tight.fallbackArrival == at(55))
        // Risk-adjusted: 25:00 + half of the 30 minute miss = 40:00.
        #expect(tight.riskAdjustedArrival == at(40))

        let safe = result.branches.first { $0.steps.first!.routeShortName == "2" }!
        #expect(!safe.hasTightTransfer)
        #expect(result.best!.id == safe.id)
    }

    // ── 4. tolerance: less waiting beats a marginally earlier arrival ─────
    @Test func withinToleranceTheBranchWithLessWaitingWins() async throws {
        let source = FakeSource(
            departures: [
                "A": [departure("early", "1", 1), departure("late", "2", 12)],
                "B": [departure("cA", "9", 16), departure("cB", "9", 24)]
            ],
            trips: [
                "early": trip(("A", 1), ("B", 13)),
                "late": trip(("A", 12), ("B", 21)),
                "cA": trip(("B", 16), ("C", 32)),
                "cB": trip(("B", 24), ("C", 30))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1", "2"], next: [leg("l2", "B", "C", ["9"])])),
            now: t0
        )

        // Leaving later gets there sooner AND stands around less (3 minutes
        // instead of 11), so nothing else is worth showing.
        #expect(result.best!.routeChain == ["2", "9"])
        #expect(result.best!.arrival == at(30))
        #expect(result.best!.totalWaitSeconds == 3 * 60)
    }
    @Test func earliestDepartureModeTakesTheFirstBusEvenThoughItWaitsLonger() async throws {
        // Same fixture as the test above: the "2" leaves later, arrives sooner
        // and waits 3 minutes instead of 11. Under EARLIEST_DEPARTURE none of
        // that matters - the user asked to be out of the door now.
        let source = FakeSource(
            departures: [
                "A": [departure("early", "1", 1), departure("late", "2", 12)],
                "B": [departure("cA", "9", 16), departure("cB", "9", 24)]
            ],
            trips: [
                "early": trip(("A", 1), ("B", 13)),
                "late": trip(("A", 12), ("B", 21)),
                "cA": trip(("B", 16), ("C", 32)),
                "cB": trip(("B", 24), ("C", 30))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1", "2"], next: [leg("l2", "B", "C", ["9"])])),
            now: t0,
            planMode: RoutinePlanMode.earliestDeparture
        )

        #expect(result.best!.routeChain == ["1", "9"])
        #expect(result.best!.departure == at(1))
        // The later, smoother option is still on screen as an alternative.
        #expect(result.branches.contains { $0.routeChain == ["2", "9"] })
    }

    // ── 5. wrong-direction candidate ─────────────────────────────────────
    @Test func candidateNotServingTheAlightStopIsDroppedTheBranchSurvives() async throws {
        let source = FakeSource(
            departures: [
                "A": [departure("wrong", "33", 2), departure("right", "33", 9)]
            ],
            trips: [
                "wrong": trip(("A", 2), ("ELSEWHERE", 15)), // opposite direction
                "right": trip(("A", 9), ("B", 25))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["33"])),
            now: t0
        )

        #expect(result.branches.count == 1)
        #expect(result.best!.steps.only.tripId == "right")
        // The 33 from A does work, so the wrong-direction attempt is not
        // reported as a problem with the 33 from A.
        #expect(result.failures.isEmpty)
    }
    @Test func wrongDirectionDeparturesDoNotUseUpTheCandidateSlots() async throws {
        let source = FakeSource(
            departures: [
                // A HÉV station: both directions leave from the same platform,
                // and the two soonest are heading the wrong way.
                "A": [
                    departure("wrong1", "H5", 2),
                    departure("wrong2", "H5", 6),
                    departure("right", "H5", 12)
                ]
            ],
            trips: [
                "wrong1": trip(("A", 2), ("OTHERWAY", 20)),
                "wrong2": trip(("A", 6), ("OTHERWAY", 24)),
                "right": trip(("A", 12), ("B", 30))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["H5"])),
            now: t0
        )

        #expect(result.branches.count == 1)
        #expect(result.best!.steps.only.tripId == "right")
    }
    @Test func aRouteThatNeverServesTheAlightStopIsReported() async throws {
        let source = FakeSource(
            departures: ["A": [departure("t1", "33", 2), departure("t2", "33", 9)]],
            trips: [
                "t1": trip(("A", 2), ("ELSEWHERE", 15)),
                "t2": trip(("A", 9), ("ELSEWHERE", 22))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["33"])),
            now: t0
        )

        #expect(result.branches.isEmpty)
        #expect(result.failures.only.reason == PresetFailureReason.routeNotServingAlight)
    }

    // ── 6. nothing left today ────────────────────────────────────────────
    @Test func noDepartureInWindowReportsAFailureInsteadOfAnEmptyScreen() async throws {
        let source = FakeSource(departures: [:], trips: [:])
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["33"])),
            now: t0
        )

        #expect(result.branches.isEmpty)
        #expect(result.failures.only.reason == PresetFailureReason.noDepartureInWindow)
        #expect(result.best == nil)
    }
    @Test func rareConnectionOnlyVisibleInTheWideWindowIsStillFound() async throws {
        let source = FakeSource(
            departures: ["A": [departure("b1", "22", 5)]],
            trips: [
                "b1": trip(("A", 5), ("B", 20)),
                "v1": scheduledTrip(("B", 95), ("C", 110))
            ],
            longWindowOnly: ["B": [departure("v1", "44", 95, live: false)]]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["22"], next: [leg("l2", "B", "C", ["44"])])),
            now: t0
        )

        #expect(result.best != nil)
        #expect(result.best!.routeChain == ["22", "44"])
        #expect(result.best!.arrival == at(110))
        #expect(!result.best!.live) // Volán leg has no realtime
    }

    // ── 7. start offset ──────────────────────────────────────────────────
    @Test func startOffsetIgnoresDeparturesYouCouldNotReach() async throws {
        let source = FakeSource(
            departures: ["A": [departure("soon", "1", 6), departure("later", "1", 16)]],
            trips: [
                "soon": trip(("A", 6), ("B", 20)),
                "later": trip(("A", 16), ("B", 30))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1"])),
            now: t0,
            startOffsetMinutes: 10
        )

        #expect(result.branches.count == 1)
        #expect(result.best!.steps.only.tripId == "later")
        // Lead time, not waiting: 18:16 is six minutes after the chosen start.
        #expect(result.best!.steps.only.waitSecondsBefore == 6 * 60)
    }

    // ── dominated branches are not shown ─────────────────────────────────
    @Test func aBranchAnotherOneBeatsOnEveryAxisIsDropped() async throws {
        let source = FakeSource(
            departures: [
                // Same leg, two acceptable routes: the "A" variant and the plain
                // one, exactly the 11 / 11A case.
                "A": [departure("early", "11A", 2), departure("late", "11", 13)],
                "B": [departure("c1", "22", 25)]
            ],
            trips: [
                "early": trip(("A", 2), ("B", 18)),
                "late": trip(("A", 13), ("B", 29)),
                "c1": trip(("B", 25), ("C", 40))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(
                leg("l1", "A", "B", ["11", "11A"], next: [leg("l2", "B", "C", ["22"])])
            ),
            now: t0
        )

        // Both reach C at 18:40 on the same 22, but the 11 leaves 11 minutes
        // later and waits longer for $0 - nothing to choose, so $0 is not shown.
        #expect(result.branches.count == 1)
        #expect(result.best!.routeChain == ["11A", "22"])
    }
    @Test func theDroppedEarlierBusIsStillListedAmongTheNextDepartures() async throws {
        let source = FakeSource(
            departures: [
                "A": [departure("early", "22", 6), departure("late", "22", 13)],
                "B": [departure("c1", "44", 25)]
            ],
            trips: [
                "early": trip(("A", 6), ("B", 15)),
                "late": trip(("A", 13), ("B", 22)),
                "c1": trip(("B", 25), ("C", 40))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(
                leg("l1", "A", "B", ["22"], next: [leg("l2", "B", "C", ["44"])])
            ),
            now: t0
        )

        // Both 22s catch the same 44: the plan keeps only the later one, but
        // someone at the stop wants to know the earlier one is coming too.
        #expect(result.branches.count == 1)
        #expect(result.best!.steps.first!.tripId == "late")
        #expect(result.nextDepartures.map { $0.tripId } == ["early", "late"])
    }
    @Test func aLaterBranchWithLessWaitingIsKeptNotTreatedAsDominated() async throws {
        let source = FakeSource(
            departures: [
                "A": [departure("early", "1", 1), departure("late", "2", 20)],
                "B": [departure("c1", "9", 24), departure("c2", "9", 30)]
            ],
            trips: [
                "early": trip(("A", 1), ("B", 15)),   // 9 minutes of standing around
                "late": trip(("A", 20), ("B", 27)),   // only 3, but a later connection
                "c1": trip(("B", 24), ("C", 45)),
                "c2": trip(("B", 30), ("C", 50))
            ]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1", "2"], next: [leg("l2", "B", "C", ["9"])])),
            now: t0
        )

        // A real trade-off: the first gets there five minutes sooner, the
        // second leaves later and stands around less. Both are kept.
        #expect(result.branches.count == 2)
        #expect(result.best!.routeChain == ["1", "9"])
    }

    // ── caching: one lookup per stop, one per trip ───────────────────────
    @Test func firstDepartureSurvivesMissingLaterDeparture() async throws {
        let source = FakeSource(
            departures: ["A": [departure("first", "1", 2, live: false)]],
            trips: ["first": scheduledTrip(("A", 2), ("B", 10))]
        )
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1"], next: [leg("l2", "B", "C", ["2"])])), now: t0
        )
        #expect(result.branches.isEmpty)
        #expect(result.nextDepartures.map { $0.tripId } == ["first"])
        #expect(result.failures.contains { $0.legId == "l2" })
    }
    @Test func firstDepartureSurvivesLaterNetworkFailure() async throws {
        let base = FakeSource(
            departures: ["A": [departure("first", "1", 2, live: false)]],
            trips: ["first": scheduledTrip(("A", 2), ("B", 10))]
        )
        let source = FailingAt(stopId: "B", base)
        let result = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1"], next: [leg("l2", "B", "C", ["2"])])), now: t0
        )
        #expect(result.branches.isEmpty)
        #expect(result.dataUnavailable)
        #expect(result.nextDepartures.map { $0.tripId } == ["first"])
    }
    @Test func walkingTransferRejectsUnreachableBusAndKeepsLaterBus() async throws {
        let alight = PresetStopRef(stopId: "B", name: "Alight", lat: 47.5, lon: 19.1)
        let board = PresetStopRef(stopId: "C", name: "Board", lat: 47.50315, lon: 19.1) // 350 m away
        let next = leg("l2", "C", "D", ["2"]).with { $0.boardStop = board }
        let root = leg("l1", "A", "B", ["1"], next: [next]).with { $0.alightStop = alight }
        let source = FakeSource(
            departures: ["A": [departure("first", "1", 2)],
                "C": [departure("too-soon", "2", 11), departure("reachable", "2", 20)]],
            trips: ["first": trip(("A", 2), ("B", 10)),
                "too-soon": trip(("C", 11), ("D", 25)), "reachable": trip(("C", 20), ("D", 35))]
        )
        let result = await PresetEvaluator(source: source).evaluate(preset(root), now: t0)
        #expect(result.best!.steps[1].tripId == "reachable")
        #expect(result.best!.steps[1].waitSecondsBefore == 600 - TransferArrival.walkingSeconds(from: alight, to: board))

        // The same decision when the first ride is already being tracked:
        // each remaining root gets its own walking time from the alight stop.
        let remaining = await PresetEvaluator(source: source).evaluate(
            preset(next), now: t0, incomingTransfer: TransferArrival(stop: alight, at: at(10))
        )
        #expect(remaining.best!.steps.only.tripId == "reachable")
        #expect(remaining.nextDepartures.map { $0.tripId } == ["reachable"])
    }
    @Test func samePlatformHasNoAddedWalkingTimeAndMissingCoordinatesUseABuffer() {
        #expect(TransferArrival.walkingSeconds(from: stop("B"), to: stop("B")) == 0)
        #expect(TransferArrival.walkingSeconds(from: stop("B"), to: stop("C")) == 120)
        #expect(TransferArrival(stop: stop("B"), at: at(10)).readyAt(stop("C")) == at(12))
    }
    @Test func secondVisitBoardingSequenceSurvivesEvaluation() async throws {
        let source = FakeSource(
            departures: ["A": [departure("loop", "1", 22)]],
            trips: ["loop": trip(("A", 2), ("B", 10), ("A", 22), ("B", 30))]
        )
        let result = await PresetEvaluator(source: source).evaluate(preset(leg("l", "A", "B", ["1"])), now: at(20))
        #expect(result.nextDepartures.only.boardStopSequence == 3)
        #expect(result.best!.arrival == at(30))
        #expect(result.best!.steps.only.stopCount == 1)
    }
    @Test func eachStopAndTripIsFetchedOncePerEvaluation() async throws {
        let source = FakeSource(
            departures: [
                "A": [departure("b1", "1", 2), departure("b2", "1", 6)],
                "B": [departure("c1", "9", 20), departure("c2", "9", 30)]
            ],
            trips: [
                "b1": trip(("A", 2), ("B", 12)),
                "b2": trip(("A", 6), ("B", 16)),
                "c1": trip(("B", 20), ("C", 40)),
                "c2": trip(("B", 30), ("C", 50))
            ]
        )
        _ = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1"], next: [leg("l2", "B", "C", ["9"])])),
            now: t0
        )

        #expect(await source.arrivalCalls == 2) // A and B, one window each
        #expect(await source.tripCalls == 4)    // b1, b2, c1, c2
    }

    // ── load progress ────────────────────────────────────────────────────
    @Test func progressCountsEachBoardStopOnceAsItsDeparturesArrive() async throws {
        // A thin first window at A forces a second, wider lookup there: still
        // one stop as far as the user is concerned.
        let source = FakeSource(
            departures: [
                "A": [departure("a1", "1", 2)],
                "B": [departure("b1", "9", 20), departure("b2", "9", 30)]
            ],
            trips: [
                "a1": trip(("A", 2), ("B", 10)),
                "b1": trip(("B", 20), ("C", 30)),
                "b2": trip(("B", 30), ("C", 40))
            ]
        )
        let seen = Reports()
        _ = await PresetEvaluator(source: source).evaluate(
            preset(leg("l1", "A", "B", ["1"], next: [leg("l2", "B", "C", ["9"])])),
            now: t0,
            onProgress: { seen.add($0) }
        )

        #expect(seen.all == [PresetLoadProgress(done: 1, total: 2, stopName: "A"), PresetLoadProgress(done: 2, total: 2, stopName: "B")])
    }
    @Test func progressTotalCountsEveryDistinctBoardStopInTheTree() async throws {
        // Two ways share the first stop; the second way's later stop is never
        // reached because nothing leaves from A on its route.
        let source = FakeSource(
            departures: ["A": [departure("a1", "1", 2)]],
            trips: ["a1": trip(("A", 2), ("B", 10))]
        )
        let seen = Reports()
        _ = await PresetEvaluator(source: source).evaluate(
            preset(
                leg("l1", "A", "B", ["1"]),
                leg("l2", "A", "D", ["7"], next: [leg("l3", "D", "E", ["8"])])
            ),
            now: t0,
            onProgress: { seen.add($0) }
        )

        #expect(seen.all == [PresetLoadProgress(done: 1, total: 2, stopName: "A")])
    }

    // ── loading speed ────────────────────────────────────────────────────
    @Test func lookupsEveryPlanNeedsRunSideBySideWithoutExtraCalls() async throws {
        let minutes = [2, 6, 10, 14, 18]
        let source = FakeSource(
            departures: [
                "A": minutes.map { departure("a\($0)", "1", $0) },
                "B": minutes.map { departure("b\($0)", "2", $0) }
            ],
            trips: Dictionary(uniqueKeysWithValues: minutes.map { ("a\($0)", trip(("A", $0), ("X", $0 + 10))) } + minutes.map { ("b\($0)", trip(("B", $0), ("X", $0 + 12))) })
        )
        let slow = SlowSource(source)
        let result = await PresetEvaluator(source: slow).evaluate(
            preset(leg("l1", "A", "X", ["1"]), leg("l2", "B", "X", ["2"])),
            now: t0
        )

        #expect(result.branches.isEmpty == false)
        // Both boards at once, then the four trips of each start at once.
        #expect(await slow.mostAtOnce >= 4)
        #expect(await source.arrivalCalls == 2)
        #expect(await source.tripCalls == 8)
    }
}

@Suite struct FirstDepartureTests {
    private let arrivals = [departure("later", "7", 12), departure("back", "7", 3), departure("short", "7", 6), departure("other", "9", 2)]
    private let trips = [
        "back": trip(("goal", 0), ("start", 3), ("depot", 9)),
        "short": trip(("start", 6), ("half", 10)),
        "later": trip(("start", 12), ("goal", 25)),
    ]

    @Test func skipsTheOtherDirectionAndShortRuns() async {
        let source = FakeSource(departures: [:], trips: trips)
        let first = await source.firstDepartures(for: preset(leg("1", "start", "goal", ["7"])), among: arrivals, now: t0)
        #expect(first["1"]?.tripId == "later")
        #expect(await source.tripCalls == 3)
    }

    @Test func anUnknownTripIsGivenTheBenefitOfTheDoubt() async {
        let source = FakeSource(departures: [:], trips: trips.filter { $0.key != "back" })
        #expect(await source.firstDepartures(for: preset(leg("1", "start", "goal", ["7"])), among: arrivals, now: t0)["1"]?.tripId == "back")
    }

    @Test func everyFirstRideHasItsOwn() async {
        let source = FakeSource(departures: [:], trips: trips)
        let routine = preset(leg("far", "start", "goal", ["7"]), leg("near", "start", "half", ["7"]), leg("other", "start", "goal", ["9"]))
        let first = await source.firstDepartures(for: routine, among: arrivals, now: t0)
        #expect(first.mapValues(\.tripId) == ["far": "later", "near": "short", "other": "other"])
        // Each trip is looked at once, whoever asks.
        #expect(await source.tripCalls == 4)
    }

    @Test func nothingWhenNoneGetsThere() async {
        let source = FakeSource(departures: [:], trips: trips)
        #expect(await source.firstDepartures(for: preset(leg("1", "start", "nowhere", ["7"])), among: arrivals, now: t0).isEmpty)
        #expect(await source.firstDepartures(for: preset(leg("1", "start", "goal", ["7"])), among: arrivals, now: at(13)).isEmpty)
    }
}
