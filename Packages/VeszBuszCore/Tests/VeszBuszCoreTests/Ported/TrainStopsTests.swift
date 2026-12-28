import Foundation
import Testing
@testable import VeszBuszCore

private func row(_ id: String, _ name: String, _ state: TrainStopState = TrainStopState.upcoming) -> TrainStopRow {
    TrainStopRow(stopId: id, name: name, scheduled: Date(epoch: 0), predicted: nil, state: state)
}

// IC 246 CITADELLA: FUTÁR stops at the border, the secondary source runs on to Ljubljana.
private let futar = [
    row("BKK_005501016_0", "Budapest-Déli", TrainStopState.passed),
    row("BKK_005504895_0", "Zalaegerszeg", TrainStopState.current),
    row("BKK_005505074_0", "Őriszentpéter")
]
private let secondary = [
    row("1:005501016_6", "Budapest-Déli"),
    row("1:005504895_0", "Zalaegerszeg"),
    row("1:005505074_0", "Őriszentpéter"),
    row("1:007943777_0", "Hodoš"),
    row("1:007942300_0", "Ljubljana")
]

@Suite struct TrainStopsTests {
    @Test func trainNumbersFromBothSources() {
        #expect(TrainNumbers.fromBkkTripId("BKK_875_74") == "875")
        #expect(TrainNumbers.fromBkkTripId("BKK_60045_36") == "60045")
        #expect(TrainNumbers.fromBkkTripId("BKK_C12345") == nil)
        #expect(TrainNumbers.fromName("875 BALATON InterCity") == "875")
        #expect(TrainNumbers.fromName("2474 személyvonat") == "2474")
        #expect(TrainNumbers.fromName("IC BALATON") == nil)
        #expect(TrainNumbers.nameWithoutNumber("875 BALATON InterCity") == "BALATON InterCity")
    }
    @Test func futarNumberWithAnExtraDigitIsTheSameTrain() {
        #expect(TrainNumbers.sameTrain("2457", "2457"))
        // BKK_27423_39 runs as train 2742, BKK_7005_85 as IC 700.
        #expect(TrainNumbers.sameTrain("27423", "2742"))
        #expect(TrainNumbers.sameTrain("7005", "700"))
        #expect(!(TrainNumbers.sameTrain("2742", "27423")))
        #expect(!(TrainNumbers.sameTrain("27423", "274")))
        #expect(!(TrainNumbers.sameTrain("27423", "2743")))
        #expect(!(TrainNumbers.sameTrain("2457", nil)))
    }
    @Test func secondaryTripIdRoundTrips() {
        let id = SecondaryTripId.make("1:36103393", serviceDate: "20261005")
        #expect(SecondaryTripId.isSecondary(id))
        #expect(SecondaryTripId.parse(id)?.tripId == "1:36103393")
        #expect(SecondaryTripId.parse(id)?.serviceDate == "20261005")
        #expect(!(SecondaryTripId.isSecondary("BKK_875_74")))
        #expect(SecondaryTripId.parse("BKK_875_74") == nil)
        #expect(SecondaryTripId.parse("x2:broken") == nil)
    }
    @Test func stationKeyIgnoresSourcePrefixAndPlatform() {
        #expect(TrainStopMerge.stationKey("BKK_005505074_0") == "005505074")
        #expect(TrainStopMerge.stationKey("1:005505074_0") == "005505074")
        #expect(TrainStopMerge.stationKey("1:005501016_6") == "005501016")
    }
    @Test func stopsAbroadAreAppendedAndHungarianStopsStayFutars() {
        let merged = TrainStopMerge.extend(futar, with: secondary)
        #expect(merged.map { $0.name } == ["Budapest-Déli", "Zalaegerszeg", "Őriszentpéter", "Hodoš", "Ljubljana"])
        #expect(Array(merged.prefix(3)) == futar)
        #expect(merged.dropFirst(3).allSatisfy { $0.isExtension && $0.state == TrainStopState.upcoming })
    }
    @Test func trainAlreadyAbroadPassesEveryHungarianStop() {
        let merged = TrainStopMerge.extend(futar, with: secondary, currentIndex: 3)
        #expect(merged.prefix(3).allSatisfy { $0.state == TrainStopState.passed })
        #expect(merged[3].state == TrainStopState.current)
        #expect(merged[4].state == TrainStopState.upcoming)
    }
    @Test func stopsBeforeTheBorderComeFirst() {
        let inbound = TrainStopMerge.extend(
            [row("BKK_005505074_0", "Őriszentpéter", TrainStopState.current), row("BKK_005501016_0", "Budapest-Déli")],
            with: [row("1:007942300_0", "Ljubljana"), row("1:005505074_0", "Őriszentpéter"), row("1:005501016_6", "Budapest-Déli")]
        )
        #expect(inbound.map { $0.name } == ["Ljubljana", "Őriszentpéter", "Budapest-Déli"])
        #expect(inbound.first!.state == TrainStopState.passed)
    }
    @Test func unrelatedTripLeavesFutarStopsAlone() {
        let other = [row("1:009999999_0", "Elsewhere")]
        #expect(TrainStopMerge.extend(futar, with: other) == futar)
        #expect(TrainStopMerge.extend(futar, with: []) == futar)
    }
    @Test func currentIndexByTimeIsTheFirstStopNotLeftYet() {
        let stops = [0, 600, 1200].enumerated().map { i, t in
            TrainStopRow(stopId: "s\(i)", name: "S\(i)", scheduled: Date(epoch: t), predicted: nil, state: TrainStopState.upcoming)
        }
        #expect(TrainStopMerge.currentIndex(stops, now: Date(epoch: 300)) == 1)
        #expect(TrainStopMerge.currentIndex(stops, now: Date(epoch: 5000)) == 2)
    }
}
