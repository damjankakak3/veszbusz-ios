import Foundation

/// A polyline measured in meters, on a local flat projection around its mean
/// latitude. Accurate well under 1% over a regional trip and cheap per tick.
public final class MeasuredLine: Sendable {
    public let points: [GeoPt]
    private let metersPerDegLon: Double
    private let metersPerDegLat = 110_540.0
    private let xs: [Double]
    private let ys: [Double]
    /// Meters along the line at each vertex.
    private let cumulative: [Double]

    public struct Projection: Sendable {
        public var metersAlong: Double
        public var segment: Int
        public var offsetMeters: Double
    }

    public init(points: [GeoPt]) {
        precondition(points.count >= 2, "a line needs two points")
        self.points = points
        let meanLat = points.reduce(0) { $0 + $1.lat } / Double(points.count)
        let perLon = 111_320 * cos(meanLat.radians)
        metersPerDegLon = perLon
        let xs = points.map { $0.lon * perLon }
        let ys = points.map { $0.lat * 110_540.0 }
        self.xs = xs
        self.ys = ys
        var total = [0.0]
        total.reserveCapacity(points.count)
        for i in 1..<points.count {
            total.append(total[i - 1] + hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]))
        }
        cumulative = total
    }

    public var lengthMeters: Double { cumulative[cumulative.count - 1] }
    public var lastSegment: Int { points.count - 2 }
    func meters(atPoint index: Int) -> Double { cumulative[index] }

    /// Nearest point on segments `fromSegment...toSegment`.
    public func project(_ p: GeoPt, fromSegment: Int = 0, toSegment: Int? = nil) -> Projection {
        let px = p.lon * metersPerDegLon
        let py = p.lat * metersPerDegLat
        let from = fromSegment.clamped(to: 0...lastSegment)
        let to = (toSegment ?? lastSegment).clamped(to: from...lastSegment)
        var best = Projection(metersAlong: cumulative[from], segment: from, offsetMeters: .greatestFiniteMagnitude)
        for i in from...to {
            let ax = xs[i], ay = ys[i]
            let dx = xs[i + 1] - ax, dy = ys[i + 1] - ay
            let len2 = dx * dx + dy * dy
            let t = len2 == 0 ? 0 : (((px - ax) * dx + (py - ay) * dy) / len2).clamped(to: 0...1)
            let d = hypot(px - (ax + t * dx), py - (ay + t * dy))
            if d < best.offsetMeters {
                best = Projection(metersAlong: cumulative[i] + t * len2.squareRoot(), segment: i, offsetMeters: d)
            }
        }
        return best
    }

    /// How far `p` is from the stretch between two places on the line.
    func offset(of p: GeoPt, from: Double, to: Double) -> Double {
        let first = segment(at: from), last = max(first, segment(at: to))
        let between = first < last ? Array(points[(first + 1)...last]) : []
        return MeasuredLine(points: [point(at: from)] + between + [point(at: to)]).project(p).offsetMeters
    }

    private func locate(_ meters: Double) -> (segment: Int, t: Double) {
        let m = meters.clamped(to: 0...lengthMeters)
        // Binary search: the map asks this several times per frame.
        var low = 0, high = lastSegment
        while low < high {
            let mid = (low + high) / 2
            if cumulative[mid + 1] < m { low = mid + 1 } else { high = mid }
        }
        let length = cumulative[low + 1] - cumulative[low]
        return (low, length == 0 ? 0 : (m - cumulative[low]) / length)
    }

    /// First segment whose end lies at or beyond `meters`.
    public func segment(at meters: Double) -> Int { locate(meters).segment }

    public func point(at meters: Double) -> GeoPt {
        let (i, t) = locate(meters)
        let a = points[i], b = points[i + 1]
        return GeoPt(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
    }

    /// Travel direction, degrees clockwise from north. Skips zero-length
    /// segments so duplicated points don't read as north.
    public func bearing(at meters: Double) -> Double {
        var i = locate(meters).segment
        while i < lastSegment && xs[i + 1] == xs[i] && ys[i + 1] == ys[i] { i += 1 }
        let deg = atan2(xs[i + 1] - xs[i], ys[i + 1] - ys[i]).degrees
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The line cut at `meters`; both parts share the cut point.
    public func split(at meters: Double) -> (travelled: [GeoPt], remaining: [GeoPt]) {
        let i = segment(at: meters)
        let cut = point(at: meters)
        return (Array(points[0...i]) + [cut], [cut] + Array(points[(i + 1)...]))
    }
}

/// A trip's line (its shape, or the stops joined up) with every stop's
/// position along it.
public final class RouteGeometry: Sendable {
    public let line: MeasuredLine
    /// Meters along the line per stop; never decreasing.
    public let stopMeters: [Double]
    private let stopSegments: [Int]
    public let usesShape: Bool

    private static let followBehindMeters = 200.0
    private static let followAheadMeters = 1_500.0
    public static let maxOffsetMeters = 150.0

    private init(line: MeasuredLine, stopMeters: [Double], stopSegments: [Int], usesShape: Bool) {
        self.line = line
        self.stopMeters = stopMeters
        self.stopSegments = stopSegments
        self.usesShape = usesShape
    }

    public static func build(stops: [JourneyStop], shape: [GeoPt]?) -> RouteGeometry? {
        let shape = (shape ?? []).filter { isValidCoordinate($0.lat, $0.lon) }
        let stopPoints = stops.map { stop in
            isValidCoordinate(stop.stop.lat, stop.stop.lon) ? GeoPt(lat: stop.stop.lat, lon: stop.stop.lon) : nil
        }
        let usesShape = shape.count >= 2
        let linePoints = usesShape ? shape : stopPoints.compactMap { $0 }
        guard linePoints.count >= 2 else { return nil }
        let line = MeasuredLine(points: linePoints)

        var meters: [Double] = []
        var segments: [Int] = []
        var segment = 0
        var last = 0.0
        var placed = 0
        for point in stopPoints {
            if point != nil, !usesShape {
                // The line runs from stop to stop: a second call on a loop is its own point.
                last = line.meters(atPoint: placed)
                segment = min(placed, line.lastSegment)
                placed += 1
            } else if let point {
                // Forward-only search keeps stop order on shapes that revisit a street.
                let projection = line.project(point, fromSegment: segment)
                segment = projection.segment
                last = max(last, projection.metersAlong)
            }
            meters.append(last)
            segments.append(segment)
        }
        return RouteGeometry(line: line, stopMeters: meters, stopSegments: segments, usesShape: usesShape)
    }

    /// Where the vehicle is along the line.
    ///
    /// With a `previous` position the search follows on from it and never moves
    /// backwards, so a lagging or resetting stop index in the feed can't make
    /// the vehicle jump. Otherwise it covers the stop before the current one to
    /// two stops ahead, so a loop can't snap it onto the wrong pass.
    public func vehicleMeters(_ journey: OnboardJourney, previous: Double? = nil) -> Double? {
        vehicleMeters(
            GeoPt(lat: journey.vehicle.lat, lon: journey.vehicle.lon),
            currentStopIndex: journey.currentStopIndex,
            previous: previous
        )
    }

    public func vehicleMeters(_ p: GeoPt, currentStopIndex: Int, previous: Double? = nil) -> Double? {
        guard isValidCoordinate(p.lat, p.lon), !stopMeters.isEmpty else { return nil }
        if let previous, let near = snapNear(p, near: previous) { return max(previous, near) }
        let current = currentStopIndex.clamped(to: 0...stopMeters.lastIndex)
        let since = (current - 1).atLeast(0)
        let until = (current + 2).atMost(stopMeters.lastIndex)
        let projection = line.project(p, fromSegment: stopSegments[since], toSegment: stopSegments[until])
        return projection.metersAlong.clamped(to: stopMeters[since]...stopMeters[until])
    }

    /// `p` on the stretch around `near`; nil when it lies too far from it.
    public func snapNear(_ p: GeoPt, near: Double, maxOffsetMeters: Double = RouteGeometry.maxOffsetMeters) -> Double? {
        let from = (near - Self.followBehindMeters).atLeast(0)
        let projection = line.project(
            p,
            fromSegment: line.segment(at: from),
            toSegment: line.segment(at: near + Self.followAheadMeters)
        )
        return projection.offsetMeters <= maxOffsetMeters ? projection.metersAlong : nil
    }

    /// Stretch the map should keep in view: the longer of the gap being
    /// travelled and the one after it, so the view doesn't jump at each stop.
    public func followSpanMeters(passedIndex: Int) -> Double? {
        guard stopMeters.count >= 2 else { return nil }
        let last = stopMeters.count - 2
        let current = passedIndex.clamped(to: 0...last)
        let next = min(current + 1, last)
        let gap: Double = stopMeters[current + 1] - stopMeters[current]
        let nextGap: Double = stopMeters[next + 1] - stopMeters[next]
        let span = max(gap, nextGap)
        return span > 0 ? span : nil
    }
}

/// Google's encoded polyline format.
public enum Polyline {
    public static func decode(_ encoded: String?) -> [GeoPt] {
        guard let bytes = encoded.map({ Array($0.utf8) }), !bytes.isEmpty else { return [] }
        var points: [GeoPt] = []
        var index = 0, lat = 0, lon = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while index < bytes.count {
                let byte = Int(bytes[index]) - 63
                index += 1
                guard byte >= 0, shift < 60 else { return nil }
                result |= (byte & 0x1f) << shift
                shift += 5
                if byte < 0x20 { return result & 1 != 0 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        while index < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat
            lon += dLon
            points.append(GeoPt(lat: Double(lat) / 1e5, lon: Double(lon) / 1e5))
        }
        return points
    }
}
