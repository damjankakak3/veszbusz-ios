import Foundation

/// What a train offers on board. The order is the display order.
public enum TrainFeature: Int, Sendable, Hashable, CaseIterable {
    case airConditioning, diningCar, bistro, firstClass, secondClass, premiumClass
    case bike, bikeReservation, noBike, wheelchairLift, wheelchair, lowFloor, accessibleWC
    case powerSocket, wifi, quietZone, familyCompartment, sleeper, couchette
    case seatReservationRequired, seatReservation, budapestPass, countryPass

    public var label: String {
        switch self {
        case .airConditioning: "Klíma"
        case .diningCar: "Étkezőkocsi"
        case .bistro: "Büfé"
        case .firstClass: "1. osztály"
        case .secondClass: "2. osztály"
        case .premiumClass: "Prémium osztály"
        case .bike: "Kerékpár szállítható"
        case .bikeReservation: "Kerékpár, helyfoglalással"
        case .noBike: "Kerékpár nem szállítható"
        case .wheelchairLift: "Akadálymentes kocsi, emelővel"
        case .wheelchair: "Akadálymentes kocsi"
        case .lowFloor: "Alacsonypadlós"
        case .accessibleWC: "Akadálymentes WC"
        case .powerSocket: "230 V-os aljzat"
        case .wifi: "Internet"
        case .quietZone: "Csendes zóna"
        case .familyCompartment: "Gyerekes fülke"
        case .sleeper: "Hálókocsi"
        case .couchette: "Fekvőhelyes kocsi"
        case .seatReservationRequired: "Helyjegy kötelező"
        case .seatReservation: "Helyjegy váltható"
        case .budapestPass: "Budapest-bérlettel"
        case .countryPass: "Országbérlettel"
        }
    }

    /// Shown as a small icon on the train list rows.
    public var isOnListRow: Bool {
        [.airConditioning, .diningCar, .bistro, .firstClass, .bike, .bikeReservation,
         .wheelchairLift, .wheelchair, .accessibleWC].contains(self)
    }
}

/// One service line of a trip, valid between two of its stops.
public struct TrainService: Hashable, Sendable {
    public var name: String
    public var fromStopIndex: Int? = nil
    public var tillStopIndex: Int? = nil
}

public struct TrainFeatureInfo: Hashable, Sendable {
    public var feature: TrainFeature
    /// "Budapest-Déli → Budapest-Kelenföld"; nil when it holds all the way.
    public var stretch: String? = nil
}

public struct TrainExtras: Hashable, Sendable {
    public var features: [TrainFeatureInfo]
    public var notes: [String] = []
    /// "Közlekedik: III.1-ig és IX.16-tól naponta."
    public var runningDays: String? = nil

    public var listRowFeatures: [TrainFeature] { features.map(\.feature).filter(\.isOnListRow).distinct { $0 } }
    public var isEmpty: Bool { features.isEmpty && notes.isEmpty && runningDays == nil }
}

/// Reads free-text service lines into features and notes. A missing line means
/// "unknown", never "not on board", so only what is listed is shown.
public enum TrainServiceCatalog {
    public static func extras(_ services: [TrainService], stopNames: [String] = [], runningDays: [String] = []) -> TrainExtras {
        var features: [TrainFeature: TrainFeatureInfo] = [:]
        var noWaitStops: [String] = []
        var noReservation: [(from: Int, stretch: String)] = []
        var notes: [String] = []
        for service in services {
            let text = service.name.folded
            if let feature = feature(of: text) {
                if feature == .bike, let note = bikeNote(text) { notes.append(note) }
                // The first line of a feature is usually the widest.
                if features[feature] == nil {
                    features[feature] = TrainFeatureInfo(feature: feature, stretch: stretch(service, stopNames))
                }
            } else if text.contains("csatlakozasra nem var") {
                if let stop = service.fromStopIndex.flatMap({ stopNames[safe: $0] }), !noWaitStops.contains(stop) {
                    noWaitStops.append(stop)
                }
            } else if text.contains("kulfoldi uti cel") {
                notes.append("Külföldi célhoz nemzetközi jegy kell a teljes útra.")
            } else if text.contains("belfoldi utazasra nem veheto igenybe") {
                notes.append("Belföldi utazásra nem vehető igénybe.")
            } else if text.contains("helyfoglalas nem lehetseges") {
                notes.append("Helyfoglalás nem lehetséges.")
            } else if text.contains("helyjegy valtasa nelkul"), let stretch = stretch(service, stopNames),
                      !noReservation.contains(where: { $0.stretch == stretch }) {
                noReservation.append((service.fromStopIndex ?? 0, stretch))
            }
        }
        if !noReservation.isEmpty {
            let stretches = noReservation.sorted(on: \.from).map(\.stretch).joined(separator: ", ")
            notes.append("Helyjegy nélkül, 2. osztályon: \(stretches)")
        }
        if !noWaitStops.isEmpty { notes.insert("Nem vár csatlakozásra: \(noWaitStops.joined(separator: ", "))", at: 0) }
        // The stronger statement makes the weaker one redundant.
        if features[.seatReservationRequired] != nil { features[.seatReservation] = nil }
        if features[.diningCar] != nil { features[.bistro] = nil }
        if features[.bikeReservation] != nil { features[.bike] = nil }
        return TrainExtras(
            features: features.values.sorted(on: \.feature.rawValue),
            notes: notes.distinct { $0 },
            runningDays: sentence(runningDays)
        )
    }

    /// Limits a bike line spells out beyond "bikes allowed".
    private static func bikeNote(_ text: String) -> String? {
        if text.contains("legfeljebb 4") { return "Kocsinként legfeljebb 4 kerékpár fér el." }
        if text.contains("6 fo felett") {
            return "Kevés a kerékpárhely, 6 főnél nagyobb csoport jelentse be előre az utat."
        }
        return nil
    }

    private static func sentence(_ lines: [String]) -> String? {
        guard let text = lines.map(\.trimmed).filter({ !$0.isEmpty }).joined(separator: " ").nonBlank else { return nil }
        let folded = text.folded
        return folded.hasPrefix("kozlekedik") || folded.hasPrefix("nem kozlekedik") ? text : "Közlekedik: \(text)"
    }

    /// First match wins; every listed part has to be in the text.
    private static let rules: [(TrainFeature, [String])] = [
        (.airConditioning, ["klimas"]),
        (.diningCar, ["etkezokocsi"]),
        (.bistro, ["bisztro"]), (.bistro, ["minibar"]), (.bistro, ["bufe"]),
        (.firstClass, ["1. osztalyu kocsi"]),
        (.secondClass, ["2. osztalyu kocsi"]),
        (.premiumClass, ["premium osztaly"]),
        (.noBike, ["kerekpar nem szallithato"]),
        (.bikeReservation, ["kerekparhely foglalasa kotelezo"]),
        (.bike, ["kerekparszallito"]), (.bike, ["kerekpar", "szallithato"]),
        (.accessibleWC, ["dedikalt wc"]),
        (.wheelchair, ["kerekesszek", "emeloberendezes nelkul"]),
        (.wheelchairLift, ["kerekesszek", "emeloberendezessel"]),
        (.lowFloor, ["alacsonypadlos"]),
        (.powerSocket, ["230 v"]),
        (.wifi, ["internet"]),
        (.quietZone, ["csendes zona"]),
        (.familyCompartment, ["kisgyermekes"]), (.familyCompartment, ["gyerekekkel utazo"]),
        (.sleeper, ["halokocsi"]),
        (.couchette, ["fekvohelyes"]),
    ]

    public static func feature(of text: String) -> TrainFeature? {
        if let rule = rules.first(where: { $0.1.allSatisfy(text.contains) }) { return rule.0 }
        if text.hasPrefix("nemzetkozi forgalomban") && text.contains("helyjegy") { return .seatReservation }
        if text.contains("helyjegy valtasa kotelezo") { return .seatReservationRequired }
        if text.contains("helyjegy valthato") { return .seatReservation }
        if text.contains("budapest-berlettel") { return .budapestPass }
        if text.contains("orszagberlettel") { return .countryPass }
        return nil
    }

    /// "A → B" when the line covers part of the trip only.
    private static func stretch(_ service: TrainService, _ stopNames: [String]) -> String? {
        guard let from = service.fromStopIndex, let till = service.tillStopIndex,
              !(from <= 0 && till >= stopNames.lastIndex),
              let fromName = stopNames[safe: from], let tillName = stopNames[safe: till] else { return nil }
        return from == till ? fromName : "\(fromName) → \(tillName)"
    }
}

/// A Volán coach or HÉV departure whose on-board services are known elsewhere.
public enum RegionalTrip: Hashable, Sendable {
    /// volan_2005_59_20261005_… is hkir:hkir_2005_59-1 in the extended source.
    case coach(routeShortName: String, sourceBase: String)
    /// Every train of a HÉV line lists the same services.
    case hev(line: String)

    private static let rowFeatures: Set<TrainFeature> = [
        .airConditioning, .wifi, .bike, .bikeReservation, .seatReservation, .seatReservationRequired, .lowFloor,
    ]

    public init?(tripId: String, routeId: String, routeShortName: String) {
        if let match = tripId.firstMatch("^volan_(\\d+)_(\\d+)_") {
            self = .coach(routeShortName: routeShortName.trimmed, sourceBase: "hkir:hkir_\(match[1])_\(match[2])")
        } else if let match = routeId.firstMatch("^BKK_(H\\d+)$") {
            self = .hev(line: match[1])
        } else {
            return nil
        }
    }

    /// The source trips of a coach; the suffix tells the calendar variant.
    public func variants(_ routeTripIds: [String]) -> [String] {
        guard case .coach(_, let base) = self else { return [] }
        return routeTripIds.filter { $0.hasPrefix("\(base)-") }
    }

    /// The icons of a departure row.
    public static func rowFeatures(_ services: [TrainService]) -> [TrainFeature] {
        TrainServiceCatalog.extras(services).features.map(\.feature).filter(rowFeatures.contains).distinct { $0 }
    }
}
