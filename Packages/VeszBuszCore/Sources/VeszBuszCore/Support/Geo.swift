import Foundation

public struct GeoPt: Hashable, Sendable, Codable {
    public var lat: Double
    public var lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}

public func isValidCoordinate(_ lat: Double, _ lon: Double) -> Bool {
    lat.isFinite && lon.isFinite && abs(lat) <= 90 && abs(lon) <= 180 && !(lat == 0 && lon == 0)
}

/// Haversine distance in meters.
public func distanceMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let dLat = (lat2 - lat1).radians
    let dLon = (lon2 - lon1).radians
    let a = sin(dLat / 2) * sin(dLat / 2)
        + cos(lat1.radians) * cos(lat2.radians) * sin(dLon / 2) * sin(dLon / 2)
    return 6_371_000 * 2 * atan2(sqrt(a), sqrt(1 - a))
}

/// Initial bearing from the first point to the second, degrees clockwise from north.
public func bearingDegrees(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let dLon = (lon2 - lon1).radians
    let y = sin(dLon) * cos(lat2.radians)
    let x = cos(lat1.radians) * sin(lat2.radians) - sin(lat1.radians) * cos(lat2.radians) * cos(dLon)
    let degrees = atan2(y, x).degrees
    return degrees < 0 ? degrees + 360 : degrees
}
