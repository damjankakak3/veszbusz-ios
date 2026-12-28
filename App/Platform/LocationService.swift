import CoreLocation
import Observation
import VeszBuszCore

/// The phone's position: short traces for finding a ride, and a steady stream
/// that keeps the app running in the background while a ride is followed.
@MainActor @Observable
final class LocationService: NSObject {
    private(set) var status: CLAuthorizationStatus
    /// The rider lets the app know only the neighbourhood: no use for finding a stop or a vehicle.
    private(set) var isCoarse: Bool
    /// Latest position, for distances on screen.
    private(set) var here: GeoPt?

    @ObservationIgnored var onFix: (@MainActor (Fix) -> Void)?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var last: CLLocation?
    @ObservationIgnored private var traces: [UUID: [CLLocation]] = [:]
    @ObservationIgnored private var askers: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var background: CLBackgroundActivitySession?
    @ObservationIgnored private var isTracking = false
    @ObservationIgnored private var isHighRate = false
    @ObservationIgnored private var hasLiveActivity = false
    @ObservationIgnored private var askedForPrecise = false

    override init() {
        status = manager.authorizationStatus
        isCoarse = manager.accuracyAuthorization == .reducedAccuracy
        super.init()
        manager.delegate = self
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    var isAllowed: Bool { status == .authorizedWhenInUse || status == .authorizedAlways }
    var isDenied: Bool { status == .denied || status == .restricted }

    /// Allowed, and to the meter.
    var isReady: Bool { isAllowed && !isCoarse }

    /// Whether the app may know where the rider is, precisely. Asks when that is still open.
    func authorize() async -> Bool {
        if status == .notDetermined {
            await withCheckedContinuation { waiting in
                askers.append(waiting)
                manager.requestWhenInUseAuthorization()
            }
        }
        if isAllowed, isCoarse, !askedForPrecise {
            askedForPrecise = true
            try? await manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Precise")
            isCoarse = manager.accuracyAuthorization == .reducedAccuracy
        }
        return isReady
    }

    // MARK: Reading the position

    /// Every position of the next `seconds`, waiting a little longer for the first.
    func trace(seconds: Double) async -> [Fix] {
        guard isAllowed else { return [] }
        let id = UUID()
        traces[id] = []
        apply()
        defer {
            traces[id] = nil
            apply()
        }
        try? await Task.sleep(for: .seconds(seconds))
        for _ in 0..<12 where traces[id]?.isEmpty == true && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
        }
        let found = traces[id] ?? []
        if !found.isEmpty { return found.map(Fix.init) }
        return manager.location.flatMap { -$0.timestamp.timeIntervalSinceNow < 60 ? [Fix($0)] : nil } ?? []
    }

    /// One good position, at most `maxAge` seconds old.
    func current(maxAge: Double = 10) async -> Fix? {
        if let last, -last.timestamp.timeIntervalSinceNow <= maxAge, last.horizontalAccuracy <= 60 { return Fix(last) }
        return RideFinder.mostAccurate(await trace(seconds: 2))
    }

    /// Direction of travel, nil when standing.
    var course: Double? {
        guard let last, last.course >= 0, last.courseAccuracy >= 0, last.courseAccuracy <= 45, last.speed >= 1 else { return nil }
        return last.course
    }

    // MARK: Following a ride

    func setTracking(_ tracking: Bool, highRate: Bool? = nil, hasLiveActivity: Bool? = nil) {
        isTracking = tracking
        isHighRate = tracking && (highRate ?? isHighRate)
        self.hasLiveActivity = hasLiveActivity ?? self.hasLiveActivity
        if tracking, isAllowed, !self.hasLiveActivity {
            // Something has to show that "while using the app" reaches into the
            // background. The Live Activity does; next to it the session's own
            // sign would take its place in the Dynamic Island.
            if background == nil { background = CLBackgroundActivitySession() }
        } else {
            background?.invalidate()
            background = nil
        }
        apply()
    }

    private func apply() {
        guard isAllowed, isTracking || !traces.isEmpty else { return manager.stopUpdatingLocation() }
        manager.desiredAccuracy = isHighRate || !traces.isEmpty ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
        manager.allowsBackgroundLocationUpdates = isTracking
        manager.showsBackgroundLocationIndicator = false
        manager.startUpdatingLocation()
    }

    private func received(_ locations: [CLLocation]) {
        let usable = locations.filter { $0.horizontalAccuracy >= 0 }
        guard let newest = usable.last else { return }
        last = newest
        let point = GeoPt(lat: newest.coordinate.latitude, lon: newest.coordinate.longitude)
        // Screens sort by distance: a few meters are not worth a redraw.
        if here.map({ distanceMeters($0.lat, $0.lon, point.lat, point.lon) > 15 }) ?? true { here = point }
        for id in traces.keys { traces[id]?.append(contentsOf: usable) }
        if isTracking { usable.forEach { onFix?(Fix($0)) } }
    }

    private func authorizationChanged(_ new: CLAuthorizationStatus, isCoarse: Bool) {
        status = new
        // "Allow once" has run out: the precise position may be asked for again.
        if isCoarse, !self.isCoarse { askedForPrecise = false }
        self.isCoarse = isCoarse
        guard new != .notDetermined else { return }
        askers.forEach { $0.resume() }
        askers = []
        if isTracking { setTracking(true) } else { apply() }
    }
}

// The manager was made on the main thread, so it answers there.
extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { received(locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let isCoarse = manager.accuracyAuthorization == .reducedAccuracy
        MainActor.assumeIsolated { authorizationChanged(status, isCoarse: isCoarse) }
    }
}

extension Fix {
    init(_ location: CLLocation) {
        self.init(
            lat: location.coordinate.latitude, lon: location.coordinate.longitude,
            accuracyMeters: location.horizontalAccuracy, timeMs: location.timestamp.epochMs,
            speedMps: location.speed >= 0 ? location.speed : nil
        )
    }
}

extension CLLocationCoordinate2D {
    init(_ point: GeoPt) { self.init(latitude: point.lat, longitude: point.lon) }
    init(_ stop: TransitStop) { self.init(latitude: stop.lat, longitude: stop.lon) }
}
