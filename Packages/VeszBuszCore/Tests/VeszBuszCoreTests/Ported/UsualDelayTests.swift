import Foundation
import Testing
@testable import VeszBuszCore

// 2026-11-23 is a Monday; Budapest is UTC+1 in winter, so 06:40Z = 07:40 local.
private let mondayMorning = date("2026-11-23T06:40:00Z")
private func stats(_ median: Int, samples: Int = 12, dayType: String = "workday", hour: Int = 7, route: String = "BKK_0070") -> DelayStats {
    DelayStats(
    stopId: "BKK_F01",
    routes: [
        route: DelayRouteStats(
            shortName: "7",
            buckets: [DelayBucket(dayType: dayType, hour: hour, medianDelaySec: median, p80DelaySec: median, lateShare: 0.5, samples: samples)])
    ])
}
private func arrival(_ predicted: Date?, scheduled: Bool = false) -> StopArrival {
    StopArrival(
    tripId: "t", routeId: "BKK_0070", routeShortName: "7", headsign: "x",
    scheduledArrival: mondayMorning, predictedArrival: predicted, scheduled: scheduled)
}

@Suite struct UsualDelayTests {
    @Test func fewSamplesShowNothing() {
        #expect(UsualDelay.minutes(stats(300, samples: 9), routeId: "BKK_0070", scheduled: mondayMorning) == nil)
    }
    @Test func smallDelaysShowNothing() {
        #expect(UsualDelay.minutes(stats(90), routeId: "BKK_0070", scheduled: mondayMorning) == nil)
        #expect(UsualDelay.minutes(stats(-110), routeId: "BKK_0070", scheduled: mondayMorning) == nil)
    }
    @Test func roundsToMinutes() {
        #expect(UsualDelay.minutes(stats(250), routeId: "BKK_0070", scheduled: mondayMorning) == 4)
        #expect(UsualDelay.minutes(stats(120), routeId: "BKK_0070", scheduled: mondayMorning) == 2)
    }
    @Test func earlyBusesAreNegative() {
        #expect(UsualDelay.minutes(stats(-150), routeId: "BKK_0070", scheduled: mondayMorning) == -3)
    }
    @Test func otherRouteOrHourShowsNothing() {
        #expect(UsualDelay.minutes(stats(300, route: "BKK_0050"), routeId: "BKK_0070", scheduled: mondayMorning) == nil)
        #expect(UsualDelay.minutes(stats(300, hour: 8), routeId: "BKK_0070", scheduled: mondayMorning) == nil)
    }
    @Test func picksSaturdayBucketOnSaturday() {
        let saturday = date("2026-11-28T06:40:00Z")
        #expect(UsualDelay.minutes(stats(300), routeId: "BKK_0070", scheduled: saturday) == nil)
        #expect(UsualDelay.minutes(stats(300, dayType: "saturday"), routeId: "BKK_0070", scheduled: saturday) == 5)
    }
    @Test func holidaysUseTheSundayBucket() {
        let christmas = date("2026-12-25T06:40:00Z") // Friday
        #expect(UsualDelay.minutes(stats(300, dayType: "sunday"), routeId: "BKK_0070", scheduled: christmas) == 5)
        let easterMonday2027 = date("2027-03-29T05:40:00Z") // summer time: 07:40 local
        #expect("sunday" == UsualDelay.dayType(easterMonday2027))
    }
    @Test func nightDeparturesUseLocalDate() {
        // Friday 23:30Z = Saturday 00:30 in Budapest
        #expect(UsualDelay.dayType(date("2026-11-27T23:30:00Z")) == "saturday")
    }
    @Test func hintFillsInWithoutAPrediction() {
        #expect(UsualDelay.applies(to: arrival(nil)))
    }
    @Test func futarOnTimeStandInIsNotLiveData() {
        // FUTÁR copies the timetable second for trips that are not on the road yet.
        #expect(UsualDelay.applies(to: arrival(mondayMorning)))
    }
    @Test func realPredictionWins() {
        #expect(!(UsualDelay.applies(to: arrival(date("2026-11-23T06:40:12Z")))))
        #expect(!(UsualDelay.applies(to: arrival(date("2026-11-23T06:43:00Z")))))
    }
    @Test func timetableOnlyStopsGetNoHint() {
        #expect(!(UsualDelay.applies(to: arrival(nil, scheduled: true))))
    }
}
