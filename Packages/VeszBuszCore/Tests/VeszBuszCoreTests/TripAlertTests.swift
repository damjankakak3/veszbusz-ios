import Foundation
import Testing
@testable import VeszBuszCore

/// What a trip's own answer says about trouble on the way.
@Suite struct TripAlertTests {
    private let server = FakeServer()

    private func repository() -> VehicleRepository {
        VehicleRepository(
            futar: FutarClient(config: testConfig, transport: server),
            rail: ExtendedRailRepository(client: ExtendedRailClient(transport: server), store: MemoryStore())
        )
    }

    private static func alert(_ id: String) -> [String: Any] {
        ["id": id, "start": 1_798_151_400, "end": 1_798_169_400, "header": ["translations": ["hu": "egyéb változás"]],
         "description": ["translations": ["hu": "<p>A <strong>6-os</strong> egész éjjel jár.</p>"]]]
    }

    /// Every trip answers with these alerts, their text only when asked for references.
    private func answer(_ ids: [String], texts: [String]? = nil) {
        let texts = Set(texts ?? ids)
        server.handler = { request in
            let full = request.path.contains("includeReferences=true")
            let stops = ["A", "B"].enumerated().map { ["stopId": $1, "stopSequence": $0, "arrivalTime": 1_798_157_000 + $0 * 120] as [String: Any] }
            var data: [String: Any] = ["entry": [
                "tripId": "T", "alertIds": ids, "mayRequireBooking": true, "stopTimes": stops,
                "vehicle": ["vehicleId": "V", "stopId": "A", "location": ["lat": 47.5, "lon": 19.0]],
            ]]
            if full {
                data["references"] = [
                    "trips": ["T": ["id": "T", "routeId": "R"]], "routes": ["R": ["id": "R", "shortName": "6", "type": "TRAM"]],
                    "alerts": Dictionary(uniqueKeysWithValues: texts.map { ($0, Self.alert($0)) }),
                ]
            }
            return .json(["status": "OK", "code": 200, "text": "OK", "data": data])
        }
    }

    @Test func aTripBringsItsAlerts() async throws {
        answer(["x"])
        let journey = try await repository().journey(tripId: "T")
        #expect(journey.alerts.map(\.summary) == ["Egyéb változás"])
        #expect(journey.alerts.first?.description == "A 6-os egész éjjel jár.")
        #expect(journey.alerts.first?.activeTo == Date(epoch: 1_798_169_400))
        #expect(journey.onRequest == true)
    }

    /// The light refresh must not wait for a text; every fifth look is a full one.
    @Test func aNewAlertAppearsAtTheNextFullLookAndAnEndedOneGoesAtOnce() async throws {
        let vehicles = repository()
        answer(["x"])
        let journey = try await vehicles.journey(tripId: "T")
        answer(["y"])
        let light = try await vehicles.refresh(journey)
        #expect(light.alerts.isEmpty)
        let later = try await vehicles.journey(tripId: "T", previous: light)
        #expect(later.alerts.map(\.id) == ["y"])
        answer([])
        #expect(try await vehicles.refresh(later).alerts.isEmpty)
    }

    @Test func numberedCharactersInAnAlertAreRead() {
        #expect("<p>Örs vezér tere M&#43;H &#x2192; Deák&nbsp;tér &amp;#43;</p>".plainText == "Örs vezér tere M+H → Deák tér &#43;")
    }

    @Test(arguments: [
        ("Pillangó utca állomás akadálymentesen nem érhető el", "Deák Ferenc tér M", false),
        ("Pillangó utca állomás akadálymentesen nem érhető el", "Pillangó utca", true),
        ("Örs vezér tere M+H állomás akadálymentesen nem érhető el", "Budapest, Örs vezér tere", true),
        ("Újpest-városkapu állomás akadálymentesen nem érhető el", "Újpest-városkapu M", true),
        ("Flórián tér és Szentlélek tér megállók akadálymentesen nem érhetők el", "Szentlélek tér H", true),
        ("Pillangó utca állomás zárva", "Deák Ferenc tér M", true),
        ("Egyéb változás", "Deák Ferenc tér M", true),
    ])
    func aBrokenLiftOnlyMattersAtItsOwnStation(summary: String, stop: String, matters: Bool) {
        #expect(StepFreeNotice.concerns(summary, stops: [stop]) == matters)
    }

    @Test func aRideForgetsTheLiftsBehindItAndBeyondTheStopItEndsAt() {
        let names = ["Alma utca", "Körte utca", "Szilva utca", "Barack utca"]
        var journey = makeJourney(
            "T", route: TransitRoute(id: "R", shortName: "6"),
            stops: names.enumerated().map { (makeStop($1, 47.5, 19 + Double($0) / 100), Date(epoch: 1_798_157_000 + $0 * 120)) }, current: 1
        )
        journey.alerts = names.map { ServiceAlert(id: $0, summary: "\($0) állomás akadálymentesen nem érhető el") } + [ServiceAlert(id: "x", summary: "Terelés")]
        #expect(journey.alertsAhead.map(\.id) == Array(names.dropFirst()) + ["x"])
        #expect(journey.settingDestination(2).alertsAhead.map(\.id) == [names[2], "x"])
    }

    @Test func validityNamesTheEndOrBothEnds() {
        let now = date("2026-12-25T00:20:00Z") // 01:20 in Budapest
        func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }
        #expect(Wording.validity(from: at(-2), to: date("2026-12-25T03:30:00Z"), now: now) == "ma 04:30-ig")
        #expect(Wording.validity(from: nil, to: date("2026-12-26T03:30:00Z"), now: now) == "holnap 04:30-ig")
        #expect(Wording.validity(from: at(-900), to: date("2027-01-05T03:30:00Z"), now: now) == "január 5. 04:30-ig")
        #expect(Wording.validity(from: date("2026-12-25T21:00:00Z"), to: date("2026-12-26T03:30:00Z"), now: now) == "Kezdete: ma 22:00, tart holnap 04:30-ig")
        #expect(Wording.validity(from: at(3), to: nil, now: now) == "Kezdete: ma 04:20")
        #expect(Wording.validity(from: at(-2), to: at(24 * 400), now: now) == nil)
        #expect(Wording.validity(from: at(-2), to: at(-1), now: now) == nil)
    }
}
