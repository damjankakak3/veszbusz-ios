import MapKit
import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// A trip on the map: travelled stretch faded, the rest in the line's colour.
struct RideMap: View {
    let journey: OnboardJourney
    let geometry: RouteGeometry?
    /// Position along the line, nil when unknown.
    var vehicleMeters: Double?
    /// Without live data there is nothing to put on the map.
    var showsVehicle = true
    @Binding var camera: MapCameraPosition
    /// Every move of the camera, whoever makes it.
    var onCamera: (MapCamera) -> Void = { _ in }
    /// Meters of the line that the marker covers, nil until the map has a scale.
    @State private var covered: Double?
    @State private var cut = Cut()

    var body: some View {
        // Cut here, once for each position, and not for every step of the marker or the camera.
        let (travelled, remaining) = cut.parts(geometry, vehicleMeters)
        MovingMap(
            map: DrawnMap(
                journey: journey, geometry: geometry, vehicleMeters: vehicleMeters, showsVehicle: showsVehicle,
                travelled: travelled, remaining: remaining,
                camera: $camera, position: camera, covered: $covered, onCamera: onCamera, scale: covered, markerMeters: vehicleMeters ?? 0
            ),
            markerMeters: vehicleMeters ?? 0
        )
    }

    /// The line in two at the vehicle, kept until either changes.
    @MainActor private final class Cut {
        private var geometry: RouteGeometry?
        private var meters: Double?
        private var last: (travelled: MKPolyline, remaining: MKPolyline)?

        func parts(_ geometry: RouteGeometry?, _ meters: Double?) -> (travelled: MKPolyline, remaining: MKPolyline) {
            if let last, self.geometry === geometry, self.meters == meters { return last }
            let line = geometry?.line, parts = meters.flatMap { line?.split(at: $0) }
            let new = (polyline(parts?.travelled ?? []), polyline(parts?.remaining ?? line?.points ?? []))
            (self.geometry, self.meters, last) = (geometry, meters, new)
            return new
        }

        private func polyline(_ points: [GeoPt]) -> MKPolyline {
            MKPolyline(coordinates: points.map(CLLocationCoordinate2D.init), count: points.count)
        }
    }
}

/// MapKit lets a moved annotation hop, so an animated change of the position takes the marker there step by step.
private struct MovingMap: View, Animatable {
    let map: DrawnMap
    /// Where the marker is drawn.
    private var markerMeters: Double

    nonisolated var animatableData: Double {
        get { markerMeters }
        set { markerMeters = newValue }
    }

    init(map: DrawnMap, markerMeters: Double) {
        self.map = map
        self.markerMeters = markerMeters
    }

    var body: some View {
        var map = map
        // Half a point is a step nobody sees. Drawing the map for each frame in between left no time for the rest of the page.
        let step = (map.scale ?? 0) / 60
        map.markerMeters = step > 0 ? (markerMeters / step).rounded() * step : markerMeters
        return map.equatable()
    }
}

private struct DrawnMap: View, Equatable {
    let journey: OnboardJourney
    let geometry: RouteGeometry?
    /// Position along the line, nil when unknown.
    let vehicleMeters: Double?
    let showsVehicle: Bool
    let travelled: MKPolyline, remaining: MKPolyline
    @Binding var camera: MapCameraPosition
    /// What `camera` was when this was made. Two bindings to the same thing are always equal.
    nonisolated(unsafe) let position: MapCameraPosition
    @Binding var covered: Double?
    let onCamera: (MapCamera) -> Void
    /// What `covered` was when this was made.
    let scale: Double?
    var markerMeters: Double
    @State private var height: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    /// The lines come from the geometry and the position, the rest never changes.
    nonisolated static func == (a: DrawnMap, b: DrawnMap) -> Bool {
        a.markerMeters == b.markerMeters && a.vehicleMeters == b.vehicleMeters && a.scale == b.scale && a.geometry === b.geometry
            && a.showsVehicle == b.showsVehicle && a.position == b.position && a.journey == b.journey
    }

    var body: some View {
        Map(position: $camera) {
            if geometry != nil {
                if travelled.pointCount > 1 { MapPolyline(travelled).stroke(line.opacity(0.35), lineWidth: 5) }
                MapPolyline(remaining)
                    .stroke(line, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            }
            ForEach(Array(journey.stops.enumerated()), id: \.offset) { index, stop in
                if stop.stop.hasCoordinates, !isUnderVehicle(index) {
                    Annotation(stop.stop.name, coordinate: CLLocationCoordinate2D(stop.stop), anchor: .center) {
                        dot(index)
                    }
                    .annotationTitles(index == journey.destinationStopIndex ? .visible : .hidden)
                }
            }
            if showsVehicle, let vehicle {
                Annotation(journey.route.shortName, coordinate: CLLocationCoordinate2D(vehicle), anchor: .center) { marker }
                    .annotationTitles(.hidden)
            }
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        // The map itself reaches under the bars and the panel.
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom } action: { height = $0 }
        .onMapCameraChange(frequency: .continuous) { context in
            onCamera(context.camera)
            guard height > 0 else { return }
            // The camera sees 30 degrees from top to bottom. Half a marker and half a stop are 25 points, more on a tilted map.
            let meters = context.camera.distance * 0.54 / height * 30
            // While following it moves all the time, by next to nothing.
            if abs(meters - (covered ?? 0)) > meters * 0.1 { covered = meters }
        }
    }

    private var hex: String { RouteColors.hex(journey.route.shortName, api: journey.route.color) }
    private var color: Color { Color(hex: hex) }
    /// Night lines are black, which a dark map would swallow.
    private var line: Color { RouteTint.color(hex, scheme) }

    /// The map may draw a stop over the vehicle, so those right under it are left out.
    private func isUnderVehicle(_ index: Int) -> Bool {
        guard showsVehicle, index != journey.destinationStopIndex, let geometry, vehicleMeters != nil,
              let stop = geometry.stopMeters[safe: index] else { return false }
        return abs(stop - markerMeters) < scale ?? max(60, geometry.line.lengthMeters * 0.03)
    }

    private var vehicle: GeoPt? {
        if vehicleMeters != nil, let line = geometry?.line { return line.point(at: markerMeters) }
        return journey.vehicle.hasValidLocation ? GeoPt(lat: journey.vehicle.lat, lon: journey.vehicle.lon) : nil
    }

    @ViewBuilder
    private func dot(_ index: Int) -> some View {
        if index == journey.destinationStopIndex {
            Image(systemName: "flag.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(7)
                .background(Color.brandFill, in: .circle)
                .overlay { Circle().stroke(.white, lineWidth: 2) }
        } else {
            // Behind the vehicle they step back like the line itself.
            if isPassed(index) {
                Circle().fill(Color(.systemGray2)).frame(width: 6, height: 6)
            } else {
                Circle().fill(Color(.systemBackground)).stroke(line, lineWidth: 2.5).frame(width: 9, height: 9)
            }
        }
    }

    private func isPassed(_ index: Int) -> Bool {
        index < journey.currentStopIndex || (index == journey.currentStopIndex && journey.isUnderway)
    }

    private var marker: some View {
        let text = Color(hex: RouteColors.readableText(on: hex))
        return Image(systemName: journey.route.type.symbol)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(text)
            .frame(width: 34, height: 34)
            .background(color, in: .circle)
            .overlay { Circle().stroke(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
    }
}

extension RouteGeometry {
    static func of(_ journey: OnboardJourney) -> RouteGeometry? {
        build(stops: journey.stops, shape: journey.encodedPolyline.map { Polyline.decode($0) })
    }

    /// The whole trip in view.
    var overview: MapCameraPosition { .showing(line.points) }

    /// The whole trip in what is free of a map of this size, above something that covers the lowest `covered` points of that.
    /// Not left to the map: it would fit the trip in anew whenever its margins change, also in the middle of a turn.
    func overview(in free: CGSize, covered: Double, of map: CGSize) -> MapCamera? {
        guard free.width > 0, free.height > covered else { return nil }
        var rect = MKMapRect.around(line.points)
        let points = min(free.width / rect.width, (free.height - covered) / rect.height)
        rect.size.height += covered / points
        let center = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        // A camera sees 30 degrees from top to bottom, 0.536 of its distance, and takes a wide map for one of 16 to 9.
        let distance = MKMetersPerMapPointAtLatitude(center.latitude) / points * max(map.height, map.width * 9 / 16) / 0.536
        return MapCamera(centerCoordinate: center, distance: distance, heading: 0, pitch: 0)
    }
}

extension CLLocationCoordinate2D {
    /// A short way off, good enough for a few hundred meters.
    func moved(meters: Double, heading: Double) -> CLLocationCoordinate2D {
        let angle = heading * .pi / 180, degree = 111_320.0
        return CLLocationCoordinate2D(
            latitude: latitude + meters * cos(angle) / degree, longitude: longitude + meters * sin(angle) / (degree * cos(latitude * .pi / 180))
        )
    }
}

extension MapCameraPosition {
    /// All the points with a little room around them.
    static func showing(_ points: [GeoPt]) -> MapCameraPosition { .rect(.around(points)) }
}

private extension MKMapRect {
    static func around(_ points: [GeoPt]) -> MKMapRect {
        let rect = points.reduce(MKMapRect.null) {
            $0.union(MKMapRect(origin: MKMapPoint(CLLocationCoordinate2D($1)), size: MKMapSize(width: 1, height: 1)))
        }
        return rect.insetBy(dx: -rect.width * 0.12 - 400, dy: -rect.height * 0.12 - 400)
    }
}

extension TransitStop {
    /// Walking directions in Apple Maps.
    @MainActor func openInMaps() {
        let item: MKMapItem
        if #available(iOS 26, *) {
            item = MKMapItem(location: CLLocation(latitude: lat, longitude: lon), address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(self)))
        }
        item.name = name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}
