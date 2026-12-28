import AppIntents
import SwiftUI
import VeszBuszCore
import VeszBuszShared
import WidgetKit

/// Control Center, the lock screen or the action button: finds the ride.
struct DetectControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "detect") {
            ControlWidgetButton(action: DetectRideIntent()) { Label("Melyik járat ez?", systemImage: "location.magnifyingglass") }
        }
        .displayName("Melyik járat ez?")
        .description("Megnyitja a VezBuszt, és megkeresi a járatot.")
    }
}

/// The next departure from the first favourite; a tap opens the stop.
struct NextDepartureControl: ControlWidget {
    struct Value {
        var title: String
        var detail: String
    }

    struct Provider: ControlValueProvider {
        var previewValue: Value { Value(title: "7E, 14:32", detail: "Blaha Lujza tér M") }

        func currentValue() async throws -> Value {
            guard let stop = SharedContainer.favorites.first else { return Value(title: "VezBusz", detail: "Nincs kedvenc megálló") }
            let now = Date()
            guard let board = await WidgetData.departures(stop.id) else {
                return Value(title: "Nincs friss adat", detail: stop.customName ?? stop.name)
            }
            let next = board.upcoming(now).first
            // The clock time stays true however old the control gets.
            return Value(title: next.map { "\($0.routeShortName), \(Budapest.clock($0.effectiveArrival))" } ?? "Nincs indulás", detail: stop.customName ?? stop.name)
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "next", provider: Provider()) { value in
            ControlWidgetButton(action: OpenFirstStopIntent()) {
                Label {
                    Text(value.title)
                    Text(value.detail)
                } icon: {
                    Image(systemName: "bus.fill")
                }
            }
        }
        .displayName("Következő indulás")
        .description("Az első kedvenc megálló következő járata.")
    }
}
