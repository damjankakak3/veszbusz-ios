import Foundation

/// How often the rider has been on this very vehicle.
public struct VehicleFamiliarity: Hashable, Sendable {
    public var label: String?
    public var routeType: RouteType
    public var isSuburbanRail: Bool
    public var previousRides: Int
    public var lastRide: Date?

    private static let sameRideMs = 12 * 3_600_000

    init(_ journey: OnboardJourney, rides: [VehicleRide], now: Date) {
        var kept: [VehicleRide] = []
        for ride in rides.sorted(by: { $0.timestamp > $1.timestamp }) {
            if let trip = ride.tripId {
                if trip == journey.tripId, now.epochMs - ride.timestamp < Self.sameRideMs { continue }
                if kept.contains(where: { $0.tripId == trip && $0.timestamp - ride.timestamp < Self.sameRideMs }) { continue }
            }
            kept.append(ride)
        }
        label = journey.vehicle.licensePlate?.nonBlank.map(leadVehicleUnit)
        routeType = journey.route.type
        isSuburbanRail = journey.route.type == .rail && !journey.route.isTrain
        previousRides = kept.count
        lastRide = kept.first.map { Date(epochMs: $0.timestamp) }
    }

    private var vehicle: String {
        switch routeType {
        case .bus: "busszal"
        case .trolleybus: "trolival"
        case .tram: "villamossal"
        case .metro: "metróval"
        case .rail: isSuburbanRail ? "HÉV-vel" : "vonattal"
        case .ferry: "hajóval"
        default: "járművel"
        }
    }

    public func summary(now: Date) -> String {
        let ride = previousRides + 1
        let sentence = "Ez már \(Wording.article(ride)) \(ride). utazás ezzel a \(vehicle)" + (label.map { " (\($0))" } ?? "")
        return lastRide.map { "\(sentence), legutóbb \(Self.day($0, now: now))" } ?? sentence
    }

    static func day(_ date: Date, now: Date) -> String {
        let calendar = Budapest.calendar
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "ma"
        case 1: return "tegnap"
        case ..<7: return ["hétfőn", "kedden", "szerdán", "csütörtökön", "pénteken", "szombaton", "vasárnap"][Budapest.weekdayIndex(date)]
        default:
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            let day = parts.day ?? 1
            let suffix = day == 1 ? "jén" : [2, 3, 6, 8, 13, 16, 18, 20, 23, 26, 28, 30].contains(day) ? "án" : "én"
            let months = ["jan.", "febr.", "márc.", "ápr.", "máj.", "jún.", "júl.", "aug.", "szept.", "okt.", "nov.", "dec."]
            let year = parts.year == calendar.component(.year, from: now) ? "" : "\(parts.year ?? 0). "
            return "\(year)\(months[(parts.month ?? 1) - 1]) \(day)-\(suffix)"
        }
    }
}

extension Database {
    /// Nil on a vehicle without a lasting id, or on the first ride.
    public func familiarity(with journey: OnboardJourney, now: Date = Date()) -> VehicleFamiliarity? {
        guard let id = storedVehicleId(journey.vehicle.vehicleId), let rides = try? rides(onVehicle: id) else { return nil }
        let found = VehicleFamiliarity(journey, rides: rides, now: now)
        return found.previousRides > 0 ? found : nil
    }
}
