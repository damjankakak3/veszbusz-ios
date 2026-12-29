import MapKit
import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// The running ride or routine over the whole screen.
struct RideScreen: View {
    @Environment(AppModel.self) private var app
    /// Stays on the page while it closes: a finished ride would leave a white card shrinking away.
    @State private var last: Page?

    enum Page: Equatable {
        case ride(OnboardJourney, RoutineTrackingState?), routine(RoutineTrackingState), arrived(OnboardJourney), failed(String)
    }

    private var current: Page? {
        let ride = app.core.ride
        if let state = app.core.routine.state {
            if case .riding = state.phase, let journey = ride.journey, ride.isActive { return .ride(journey, state) }
            return .routine(state)
        }
        return ride.arrived.map(Page.arrived) ?? ride.journey.map { .ride($0, nil) } ?? ride.error.map(Page.failed)
    }

    var body: some View {
        Group {
            switch current ?? last {
            case .ride(let journey, let state): RideView(journey: journey, routine: state)
            case .routine(let state): RoutineRideView(state: state)
            case .arrived(let journey): ArrivedView(journey: journey)
            case .failed(let error):
                ContentUnavailableView {
                    Label("Megszakadt a követés", systemImage: "bus.fill")
                } description: {
                    Text(error)
                } actions: {
                    Button("Járat keresése") {
                        app.core.ride.clearError()
                        app.open(AppURL.detect)
                    }
                    .mainButton()
                    Button("Bezárás") { close() }.sideButton()
                }
            case nil: Color.clear
            }
        }
        .onChange(of: current, initial: true) { _, page in
            // Nothing left: stopped here, from the lock screen or from a notification.
            if let page { last = page } else { app.showsRide = false }
        }
        .animation(.smooth, value: app.core.routine.state?.phase)
        .notices(isOpen: app.showsRide)
    }

    private func close() {
        app.core.ride.clearError()
        app.showsRide = false
    }
}

/// Position, speed and distances, worked out every second.
@MainActor @Observable
final class RideModel {
    private(set) var metrics: JourneyMetrics?
    private(set) var geometry: RouteGeometry?
    private(set) var meters: Double?
    private(set) var familiarity: VehicleFamiliarity?

    /// The panel covers the map: the marker need not glide where nobody sees it.
    @ObservationIgnored var isMapHidden = false

    /// Where the map's camera is, and since when.
    @ObservationIgnored private(set) var camera: (at: MapCamera, since: Date)?

    @ObservationIgnored private var tripId: String?
    @ObservationIgnored private var shape: String?
    /// The last one tried. A broken shape is not tried again every second.
    @ObservationIgnored private var built: String?
    @ObservationIgnored private var stopIds: [String] = []
    @ObservationIgnored private var position = VehiclePositionTracker()
    @ObservationIgnored private var speed = SpeedTracker()

    func run(_ core: AppCore) async {
        while !Task.isCancelled {
            if let journey = core.ride.journey { tick(journey, core.ride.latestFix, core.ride.startedAt) }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func tick(_ journey: OnboardJourney, _ fix: Fix?, _ startedAt: Date?) {
        // Light refreshes come without the shape; the first one stays.
        if tripId != journey.tripId { shape = nil }
        shape = journey.encodedPolyline ?? shape
        let ids = journey.stops.map(\.stop.id)
        if tripId != journey.tripId || ids != stopIds || (geometry?.usesShape != true && shape != built) {
            built = shape
            geometry = RouteGeometry.build(stops: journey.stops, shape: shape.map { Polyline.decode($0) })
            tripId = journey.tripId
            stopIds = ids
        }
        let now = Date()
        let phone = fix.map {
            PhoneFix(
                point: GeoPt(lat: $0.lat, lon: $0.lon), accuracyMeters: $0.accuracyMeters, speedMps: $0.speedMps, ageMs: now.epochMs - $0.timeMs
            )
        }
        let place = geometry.flatMap { position.update(geometry: $0, journey: journey, fix: phone) }
        let reading = speed.update(
            vehicleMeters: place?.feedMeters, vehicleUpdateMs: journey.vehicle.lastUpdate?.epochMs,
            gps: fix.map { GpsSample(speedMps: $0.speedMps, accuracyMeters: $0.accuracyMeters, timestampMs: $0.timeMs) }, nowMs: now.epochMs,
            fastestKmh: journey.route.type == .rail ? 165 : 110
        )
        let new = JourneyMetrics.compute(
            journey: journey, geometry: geometry, vehicleMeters: place?.meters, speed: reading, sessionStartedAt: startedAt, now: now
        )
        if new != metrics { metrics = new }
        // The marker glides along with the camera instead of hopping once a second.
        if place?.meters != meters { withAnimation(meters == nil || isMapHidden ? nil : .linear(duration: 1)) { meters = place?.meters } }
    }

    func cameraMoved(_ new: MapCamera) { camera = (new, .now) }

    func loadFamiliarity(_ core: AppCore, _ journey: OnboardJourney) async {
        familiarity = await core.database.familiarity(with: journey)
    }
}

/// Riding: the map behind, everything else on a panel the rider can pull up.
struct RideView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var isCalm
    let journey: OnboardJourney
    let routine: RoutineTrackingState?

    @State private var model = RideModel()
    @State private var camera = MapCameraPosition.automatic
    /// Chosen with the button: the vehicle, or else the whole trip.
    @State private var follows = true
    /// The rider has moved the map. It goes back to the vehicle by itself: a map that is touched by accident must not lose it.
    @State private var looksAround = false
    /// The map is where the rider has put it.
    @State private var isMoved = false
    /// The phone is being turned. What the map does meanwhile is not the rider's doing.
    @State private var isTurning = false
    /// Those the map had before the turn, until it stands upright again.
    @State private var margins: EdgeInsets?
    @State private var savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var level = PanelLevel.middle
    @State private var asksToStop = false
    @State private var page = MapPage()

    /// What the panel covers of the map in the middle and at its lowest.
    private static let middleRoom = 420.0, lowRoom = 250.0
    /// And how wide it is beside the map, on a phone lying on its side.
    private static let sideRoom = 380.0
    private static let pitch = 35.0

    var body: some View {
        // Not a group: turning the phone would run what comes and goes with the page once for each layout.
        ZStack(alignment: .leading) {
            // One map for both ways to hold the phone, or there would be nothing to turn.
            GeometryReader { space in
                let page = MapPage(space), place = place(on: page)
                MapStage(size: place.size, center: place.center, swings: swings, begin: begin, swing: swing, end: swung) {
                    map.safeAreaPadding(margins ?? place.margins)
                }
                .frame(width: page.size.width, height: page.size.height)
                .ignoresSafeArea()
            }
            PullUpPanel(level: $level, side: isWide ? Self.sideRoom : nil) { panel }
        }
        // Over the panel's shade, which covers the map: these have to work however far up the panel is.
        .overlay(alignment: .top) { controls.padding(.leading, isWide ? Self.sideRoom : 0) }
        // Pulling the list down refreshes it. The arrow folds the page away.
        .interactiveDismissDisabled()
        .whileVisible { await model.run(app.core) }
        .task(id: journey.vehicle.vehicleId) { await model.loadFamiliarity(app.core, journey) }
        .onAppear {
            // Following the map with the phone in hand: it must not go dark every half minute.
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            // A routine that goes on without this ride looks for the next one, and needs every meter for that.
            if !app.core.routine.isActive || app.core.ride.isActive { app.core.ride.platform?.setHighRateLocation(false) }
            UIApplication.shared.isIdleTimerDisabled = false
        }
        // Only the map needs every meter, and a locked phone shows none, also when a routine opens this page in the pocket.
        // A ride by the timetable has turned it off, so it is asked for again when that one goes live.
        .onChange(of: [phase != .background, journey.scheduleOnly], initial: true) { _, now in
            app.core.ride.platform?.setHighRateLocation(now[0])
        }
        .onChange(of: isMapHidden, initial: true) { model.isMapHidden = isMapHidden }
        .onGeometryChange(for: MapPage.self) { MapPage($0) } action: { page = $0 }
        .onChange(of: model.meters, initial: true) { if !isTurning { follow() } }
        .onChange(of: page) { if !isTurning { follow() } }
        .onChange(of: swings) { follow() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onChange(of: level) { follow(.smooth(duration: 0.5)) }
        .task(id: looksAround) { if looksAround { await waitForRider() } }
    }

    private var panel: some View { RidePanel(journey: journey, routine: routine, model: model, asksToStop: $asksToStop) }

    private var map: some View {
        RideMap(
            journey: journey, geometry: model.geometry, vehicleMeters: model.meters, showsVehicle: !journey.scheduleOnly,
            camera: $camera, onCamera: model.cameraMoved
        )
        .onChange(of: camera.positionedByUser) { _, moved in
            guard moved, !isTurning else { return }
            isMoved = true
            if follows { looksAround = true }
        }
    }

    private var isFollowing: Bool { follows && !looksAround }
    private var isWide: Bool { height == .compact }
    private var isMapHidden: Bool { level == .high && !isWide }
    /// A map that swings is about four times as large as the page, which is more to draw.
    private var swings: Bool { !isCalm && !savesPower }

    /// Where the map is on the page. Its margins are always those of the lowest panel: when they change, the map is cut off
    /// and jumps until they are at rest. And Apple's name stands right above the panel, not in the middle of the map.
    private func place(on page: MapPage) -> MapPlace {
        let edges = page.edges, size = page.size
        let free = CGRect(
            x: edges.leading + (isWide ? Self.sideRoom : 0), y: edges.top,
            width: max(0, size.width - edges.leading - edges.trailing - (isWide ? Self.sideRoom : 0)),
            height: max(0, size.height - edges.top - edges.bottom - (isWide ? 0 : Self.lowRoom))
        )
        // One that does not swing is as large as the page.
        guard swings, let reach = page.reach(side: Self.sideRoom, low: Self.lowRoom) else {
            return MapPlace(size: size, center: CGPoint(x: size.width / 2, y: size.height / 2), free: free)
        }
        // Always as large, and the spot always as far from its middle: the map looks the same then however the phone is held.
        return MapPlace(
            size: CGSize(width: reach.side * 2, height: reach.up + reach.down),
            center: CGPoint(x: free.midX, y: free.midY + (reach.down - reach.up) / 2), free: free
        )
    }

    /// The page is being turned, the map is not.
    private func begin() { (margins, isTurning) = (place(on: page).margins, true) }

    /// The page is at rest and the map comes round, also back to the vehicle when the rider has looked around.
    private func swing() -> MapCamera? {
        if follows { (looksAround, isMoved) = (false, false) }
        return isMoved ? nil : follows ? chase : overview
    }

    /// The map is where it was to go. Its new margins have the same middle, so nothing moves.
    private func swung(_ goal: MapCamera?) {
        var now = Transaction()
        now.disablesAnimations = true
        withTransaction(now) {
            (margins, isTurning) = (nil, false)
            if let goal { camera = .camera(goal) }
        }
    }

    /// Until the map has been left alone for a while. When it has hardly moved, that was no look around at all.
    private func waitForRider() async {
        let start = model.camera?.at, begun = Date.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            let rest = Date.now.timeIntervalSince(max(model.camera?.since ?? begun, begun))
            if rest > 8 || (rest > 1 && start.map { isNear($0) } ?? false) { break }
        }
        guard !Task.isCancelled else { return }
        looksAround = false
        isMoved = false
        if !isTurning { follow() }
    }

    private func isNear(_ start: MapCamera) -> Bool {
        guard let now = model.camera?.at else { return true }
        let moved = MKMapPoint(start.centerCoordinate).distance(to: MKMapPoint(now.centerCoordinate))
        let turned = abs((now.heading - start.heading + 540).truncatingRemainder(dividingBy: 360) - 180)
        // The camera sees 30 degrees from top to bottom, 0.54 of its distance. This much is a brush of the thumb, more was meant.
        return moved < start.distance * 0.02 && abs(now.distance / start.distance - 1) < 0.1 && turned < 10 && abs(now.pitch - start.pitch) < 10
    }

    private var controls: some View {
        GlassGroup {
            HStack {
                FloatingButton("Követés összecsukása", symbol: "chevron.down") { app.showsRide = false }
                Spacer()
                // Also at the end of the stops, but nobody should have to scroll there to get off.
                FloatingButton(routine == nil ? "Követés befejezése" : "Rutin leállítása", symbol: "stop.fill", isDestructive: true) { asksToStop = true }
                FloatingButton(isFollowing ? "Teljes útvonal" : "Jármű követése", symbol: isFollowing ? "map" : "location.north.line.fill") {
                    follows = !isFollowing
                    looksAround = false
                    isMoved = false
                    follow()
                }
            }
        }
        .padding(.horizontal, 16)
        // On its side the phone has no status bar to keep clear of.
        .padding(.top, isWide ? 16 : 4)
    }

    /// What the panel covers beyond the map's own margin.
    private var covered: Double { level == .low || isWide ? 0 : Self.middleRoom - Self.lowRoom }

    private func follow(_ animation: Animation = .linear(duration: 1)) {
        // Nothing of the map is to be seen then.
        guard !isMapHidden else { return }
        guard follows, model.geometry != nil else {
            if !isMoved, let overview { withAnimation(isCalm ? nil : .default) { camera = .camera(overview) } }
            return
        }
        guard !looksAround, let chase else { return }
        withAnimation(animation) { camera = .camera(chase) }
    }

    /// The whole trip.
    private var overview: MapCamera? {
        let place = place(on: page)
        return model.geometry?.overview(in: place.free.size, covered: covered, of: place.size)
    }

    /// Behind the vehicle, looking where it goes.
    private var chase: MapCamera? {
        guard let geometry = model.geometry, let meters = model.meters else { return nil }
        let span = geometry.followSpanMeters(passedIndex: (model.metrics?.passedStopCount ?? 1) - 1) ?? 600
        // Stations are far apart; closer up a train is a dot in a field.
        // Chosen for a map as high as a phone held upright. Another one shows as much in a point, and more or less of it.
        let high = place(on: page).size.height, long = max(page.size.width, page.size.height)
        let distance = min(max(span * 2.6, 900), journey.route.type == .rail ? 20_000 : 6_000) * (long > 0 ? high / long : 1)
        // With reduced motion the map lies flat and does not turn.
        let heading = isCalm ? 0 : geometry.line.bearing(at: meters), pitch = isCalm ? 0 : Self.pitch
        var center = CLLocationCoordinate2D(geometry.line.point(at: meters))
        // Looking a little behind puts the vehicle in the middle of what a higher panel leaves free.
        if covered > 0, high > 0 {
            // The camera sees 30 degrees from top to bottom, and a tilted map is shorter.
            let behind = covered / 2 * distance * 0.54 / high / cos(pitch * .pi / 180)
            center = center.moved(meters: -behind, heading: heading)
        }
        return MapCamera(centerCoordinate: center, distance: distance, heading: heading, pitch: pitch)
    }
}

/// The page the map is on, to the edges of the screen.
private struct MapPage: Equatable {
    var size = CGSize.zero
    var edges = EdgeInsets()

    init() {}
    init(_ space: GeometryProxy) {
        edges = space.safeAreaInsets
        size = CGSize(width: space.size.width + edges.leading + edges.trailing, height: space.size.height + edges.top + edges.bottom)
    }

    /// How large the map has to be to swing round after the turned page. The same whichever way the phone is held.
    @MainActor func reach(side: Double, low: Double) -> MapReach? {
        guard size.width > 0, size.height > 0 else { return nil }
        // Beside the camera, and on a phone without a home button that is as much on every side it can be on.
        let edge = Double(max(edges.top, edges.leading, edges.trailing)), isRound = edge > 24
        let short = Double(min(size.width, size.height)), long = Double(max(size.width, size.height))
        let key = [short, long, edge]
        if let last = Self.last, last.key == key { return last.reach }
        let page = MapReach.Point(short, long)
        let upright = MapReach.Point(short / 2, (long - low + (isRound ? edge - 34 : 20)) / 2)
        let lying = MapReach.Point((side + long) / 2, (short - (isRound ? 20 : 0)) / 2)
        let reach = MapReach(page: page, upright: upright, lying: lying, panel: side, corner: isRound ? 40 : 0)
        Self.last = (key, reach)
        return reach
    }

    @MainActor private static var last: (key: [Double], reach: MapReach)?
}

private struct MapPlace {
    let size: CGSize
    /// On the page, which it may reach beyond.
    let center: CGPoint
    /// What of the page nothing covers.
    let free: CGRect

    var margins: EdgeInsets {
        let left = center.x - size.width / 2, top = center.y - size.height / 2
        return EdgeInsets(top: free.minY - top, leading: free.minX - left, bottom: top + size.height - free.maxY, trailing: left + size.width - free.maxX)
    }
}

private struct RidePanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.now) private var now
    let journey: OnboardJourney
    let routine: RoutineTrackingState?
    let model: RideModel
    @Binding var asksToStop: Bool
    @State private var isScrolled = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Holds the gap under the grabber, so scrolling back up keeps it.
                    header.padding(.top, 22).id("header")
                    if let metrics = model.metrics { RideNumbers(journey: journey, metrics: metrics).pullsPanel(isScrolled: isScrolled) }
                    PendingInviteCard()
                    GroupTripCard()
                    if let routine { RoutineRidingCards(state: routine) }
                    RideStops(
                        journey: journey, isRoutine: routine != nil, passedStops: model.metrics?.passedStopCount,
                        minutesToNext: model.metrics?.minutesToNextStop
                    ).equatable()
                    footer
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
            .onScrollGeometryChange(for: Bool.self) { @Sendable in $0.contentOffset.y + $0.contentInsets.top > 1 } action: { isScrolled = $1 }
            // What scrolls up fades out before it reaches the grabber.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.5, y: 0.4), endPoint: .bottom).frame(height: 22)
                    Color.black
                }
                .ignoresSafeArea()
            }
            .onChange(of: journey.destinationStopIndex) { withAnimation { scroll.scrollTo("header", anchor: .top) } }
        }
        .refreshable { await app.core.ride.refreshNow() }
        .settles([
            model.metrics == nil, model.metrics?.isAtStop == true, model.familiarity == nil, journey.destinationStopIndex == nil,
            journey.alertsAhead.isEmpty, app.core.share.group == nil, app.core.share.pendingInvite == nil,
        ])
        .settles([routine?.offRoutine?.tripId ?? "", journey.tripId])
        .sensoryFeedback(.selection, trigger: journey.destinationStopIndex)
        .confirmationDialog(routine == nil ? "Befejezed a követést?" : "Leállítod a rutint?", isPresented: $asksToStop, titleVisibility: .visible) {
            Button(routine == nil ? "Követés befejezése" : "Rutin leállítása", role: .destructive) {
                app.showsRide = false
                app.stopRide()
            }
        }
    }

    @ViewBuilder private var header: some View {
        let badge = RouteBadge(journey.route.shortName.isEmpty ? journey.vehicle.routeShortName : journey.route.shortName, color: journey.route.color, size: .large)
        // Beside the badge and the button, large text would lose the end of the name, which is where the ride goes.
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack {
                        badge
                        Spacer(minLength: 4)
                    }
                    .pullsPanel(isScrolled: isScrolled)
                    LiveShareButton()
                }
                heading.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).pullsPanel(isScrolled: isScrolled)
            }
        } else {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    badge
                    heading.lineLimit(2)
                    Spacer(minLength: 4)
                }
                .pullsPanel(isScrolled: isScrolled)
                LiveShareButton()
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(direction).font(.headline)
            HStack(spacing: 7) {
                if journey.scheduleOnly { Image(systemName: "clock") }
                Text(freshness)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var direction: String {
        let headsign = journey.vehicle.headsign
        if headsign.isEmpty { return journey.route.longName }
        guard journey.route.isTrain, let origin = journey.stops.first?.stop.name else { return headsign.headsignEnd }
        return .way(origin, headsign.headsignEnd)
    }

    private var freshness: String {
        if journey.scheduleOnly { return "Csak menetrend" }
        if app.core.ride.isStale { return "Nincs kapcsolat" }
        guard let updated = journey.vehicle.lastUpdate else { return "Nincs friss járműadat" }
        let age = Int(now.timeIntervalSince(updated))
        return switch age {
        case ..<20: "Élő, most frissült"
        case ..<180: "Élő, \(Wording.age(seconds: age)) frissült"
        default: "Nincs friss járműadat"
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let familiarity = model.familiarity, familiarity.previousRides > 0 {
                Label(familiarity.summary(now: now), systemImage: "clock.arrow.circlepath").labelStyle(.note).font(.footnote).foregroundStyle(.secondary)
            }
            if !journey.alertsAhead.isEmpty { AlertsRow(alerts: journey.alertsAhead).disclosureGroupStyle(SteadyDisclosureStyle()) }
            Button(role: .destructive) { asksToStop = true } label: {
                Label(routine == nil ? "Követés befejezése" : "Rutin leállítása", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .sideButton()
            .tint(.red)
        }
    }
}

/// The stops of the ride. Apart from the numbers above, which change every second: a long line has forty rows to build.
private struct RideStops: View, Equatable {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let journey: OnboardJourney
    let isRoutine: Bool
    let passedStops: Int?
    let minutesToNext: Int?
    @State private var showsPassed = false

    nonisolated static func == (a: RideStops, b: RideStops) -> Bool {
        a.passedStops == b.passedStops && a.minutesToNext == b.minutesToNext && a.isRoutine == b.isRoutine && a.journey == b.journey
    }

    var body: some View {
        let rows = journey.timeline(now: now), hidden = max(0, journey.currentStopIndex - 1), first = showsPassed ? 0 : hidden
        return VStack(alignment: .leading, spacing: 12) {
            if journey.destinationStopIndex == nil, !isRoutine, journey.currentStopIndex < rows.count - 1 {
                GetOffMenu(stops: journey.stops.enumerated().compactMap { index, stop in
                    index > journey.currentStopIndex && stop.dropOffAllowed != false ? .init(id: index, name: stop.stop.name) : nil
                }).equatable()
            }
            if !app.canNotify {
                Label("Az értesítések ki vannak kapcsolva, így leszállás előtt sem jön jelzés.", systemImage: "bell.slash").labelStyle(.note)
                    .font(.footnote).foregroundStyle(.secondary)
                AppSettingsButton().sideButton()
            } else if !app.core.preferences.focusHintSeen {
                Label("Fókusz módban az értesítés néma, hacsak nem engedélyezed ott a VezBuszt.", systemImage: "moon").labelStyle(.note)
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Rendben") { withAnimation { app.core.preferences.focusHintSeen = true } }.sideButton()
            }
            if hidden >= 2 { PassedStopsButton(count: hidden, isOpen: $showsPassed) }
            // Not lazy: before iOS 26 a lazy stack builds its rows on the render thread during animations, and Swift stops the app there.
            VStack(spacing: 0) {
                ForEach(rows.dropFirst(hidden >= 2 ? first : hidden)) { row in
                    let stop = TimelineRow(
                        stop: noted(row), color: RouteColors.hex(journey.route.shortName, api: journey.route.color),
                        symbol: journey.route.type.symbol,
                        isFirst: row.id == (hidden >= 2 ? first : hidden), isLast: row.id == rows.count - 1
                    )
                    let isPicked = row.id == journey.destinationStopIndex
                    // By the timetable a ride always goes somewhere: there is only another stop to choose.
                    if row.id > journey.currentStopIndex, !isRoutine, journey.stops[row.id].dropOffAllowed != false, !(isPicked && journey.scheduleOnly) {
                        Button { isPicked ? app.core.ride.clearDestination() : app.core.ride.setDestination(row.id) } label: { stop.contentShape(.rect) }
                            .buttonStyle(.plain)
                            .accessibilityHint(isPicked ? "Törli a célmegállót" : "Ez lesz a célmegálló")
                    } else {
                        stop
                    }
                }
            }
        }
    }

    private func noted(_ row: TimelineStop) -> TimelineStop {
        var row = row
        // It cannot be "now" at two stops ahead, nor sooner than at the next one.
        let isAhead = row.id >= passedStops ?? .max
        let minutes = max(
            Wording.minutes(from: now, to: row.time ?? now), row.id > journey.currentStopIndex + 1 ? 1 : 0,
            isAhead ? minutesToNext ?? 0 : 0
        )
        switch row.mark {
        case .destination: row.note = "Itt szállsz le · \(Wording.lead(minutes))"
        case .upcoming, .end: row.note = Wording.lead(minutes) + (journey.stops[row.id].dropOffAllowed == false ? " · csak felszállás" : "")
        default: break
        }
        return row
    }
}

/// Where to get off, for those who do not think of tapping a stop. Compared by its stops: a menu that is built anew
/// every second, like the rest of the panel, would jump under the finger.
private struct GetOffMenu: View, Equatable {
    struct Choice: Identifiable, Hashable, Sendable {
        let id: Int
        let name: String
    }

    @Environment(AppModel.self) private var app
    let stops: [Choice]

    nonisolated static func == (a: GetOffMenu, b: GetOffMenu) -> Bool { a.stops == b.stops }

    var body: some View {
        Menu {
            ForEach(stops) { stop in Button(stop.name) { app.core.ride.setDestination(stop.id) } }
        } label: {
            Label("Válassz leszállóhelyet", systemImage: app.canNotify ? "bell.badge" : "flag").frame(maxWidth: .infinity)
        }
        .menuOrder(.fixed)
        .sideButton()
    }
}

/// Next stop large, then what is left of the ride.
private struct RideNumbers: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.now) private var now
    let journey: OnboardJourney
    let metrics: JourneyMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EndsRow(alignment: .firstTextBaseline, gap: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(metrics.isPastDestination ? "A járat már túlment rajta" : metrics.isStopped ? "Most áll" : metrics.isAtStop ? "Most itt jár" : metrics.isNextDestination ? "Következő, itt szállsz le" : "Következő megálló")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(metrics.nextStopName ?? "").font(.title2.weight(.bold)).lineLimit(isLarge ? nil : 2).minimumScaleFactor(0.8)
                }
            } trailing: {
                if !metrics.isAtStop, !metrics.isPastDestination, let minutes = metrics.minutesToNextStop {
                    VStack(alignment: isLarge ? .leading : .trailing, spacing: 2) {
                        HStack(spacing: 5) {
                            LiveMark(live: !journey.scheduleOnly)
                            Text(minutes <= 0 ? "most" : "\(minutes) perc")
                                .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(journey.scheduleOnly ? Color.primary : .brand)
                                .contentTransition(.numericText())
                        }
                        // In traffic the minutes jump, the distance does not.
                        if let meters = metrics.metersToNextStop, meters > 0 {
                            Text(formatMeters(meters)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
            RideStrip(metrics: metrics, color: RouteColors.hex(journey.route.shortName, api: journey.route.color))
            if isLarge {
                VStack(alignment: .leading, spacing: 10) { tiles }
            } else {
                HStack(alignment: .top, spacing: 0) { tiles }.fixedSize(horizontal: false, vertical: true)
            }
            let last = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            last {
                Text(timeLeft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let ridden = metrics.elapsedMinutes, ridden > 0 {
                    Text("\(JourneyFormat.minutesCompact(ridden)) úton").monospacedDigit().layoutPriority(1)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        }
        .animation(.smooth, value: metrics.nextStopName)
        // What comes or goes here moves the numbers next to it.
        .animation(.smooth, value: [speed == nil, arrivalNote == nil, metrics.isAtStop, metrics.isStopped, (metrics.elapsedMinutes ?? 0) > 0])
    }

    private var isLarge: Bool { textSize.isAccessibilitySize }

    @ViewBuilder private var tiles: some View {
        tile("Érkezés", Budapest.clock(metrics.arrival), arrivalNote)
        Divider()
        tile("Hátralévő", metrics.metersRemaining.map { "\(JourneyFormat.distanceKm($0)) km" } ?? "\(journey.stopsRemaining)", stopsNote)
        if let speed {
            Divider()
            tile("Sebesség", speed, metrics.speed.source == .estimated ? "becsült" : nil)
        }
    }

    /// The title names the terminus already.
    private var timeLeft: String {
        let minutes = Wording.minutes(from: now, to: metrics.arrival)
        guard metrics.destinationIsTerminus else { return "Cél: \(metrics.destinationName) · \(Wording.lead(minutes))" }
        return minutes <= 0 ? "Végállomás" : "\(JourneyFormat.minutes(minutes)) a végállomásig"
    }

    private var arrivalNote: String? {
        metrics.delayMinutes == 0 ? nil : DelayText.words(metrics.delayMinutes)
    }

    private var stopsNote: String {
        "\(max(0, metrics.destinationIndex - metrics.passedStopCount + 1)) megálló"
    }

    private var speed: String? { metrics.speed.kmh.map { $0 < 3 ? "áll" : "\(Int($0.rounded())) km/h" } }

    private func tile(_ title: String, _ value: String, _ note: String?) -> some View {
        VStack(alignment: isLarge ? .leading : .center, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.7)
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(isLarge ? nil : 1).minimumScaleFactor(0.8) }
        }
        .frame(maxWidth: .infinity, alignment: isLarge ? .leading : .center)
        .accessibilityElement(children: .combine)
    }
}

/// How far along the way, with a tick for every stop.
private struct RideStrip: View {
    let metrics: JourneyMetrics
    let color: String

    var body: some View {
        Canvas { @Sendable [metrics, color] context, size in
            let bar = CGRect(x: 0, y: size.height / 2 - 3, width: size.width, height: 6)
            context.fill(Path(roundedRect: bar, cornerRadius: 3), with: .style(.quaternary))
            var done = bar
            done.size.width = max(6, size.width * metrics.progress)
            context.fill(Path(roundedRect: done, cornerRadius: 3), with: .style(RouteTint(color)))
            for (index, fraction) in metrics.stopFractions.enumerated() {
                let along: CGFloat = size.width * CGFloat(fraction)
                let x: CGFloat = min(max(along, 3), size.width - 3)
                let dot = CGRect(x: x - 2, y: size.height / 2 - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: dot), with: .color(index < metrics.passedStopCount ? .white : .gray))
            }
        }
        .frame(height: 12)
        .animation(.linear(duration: 1), value: metrics.progress)
        .accessibilityLabel("Az út \(Int(metrics.progress * 100)) százaléka megvan")
    }
}

/// The end of a single ride.
struct ArrivedView: View {
    @Environment(AppModel.self) private var app
    let journey: OnboardJourney

    var body: some View {
        // The largest text needs more than a screen.
        ViewThatFits(in: .vertical) {
            page
            ScrollView { page }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var page: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(Color.brand)
                .symbolEffect(.bounce, options: .nonRepeating)
            Text("Megérkeztél").font(.title3.weight(.medium)).foregroundStyle(.secondary)
            Text(journey.destinationStop?.stop.name ?? journey.vehicle.headsign.headsignEnd).font(.largeTitle.weight(.bold)).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                RouteBadge(journey.route.shortName, color: journey.route.color)
                Text(Budapest.clock(journey.destinationStop?.effectiveArrival ?? Date())).font(.title3).monospacedDigit()
            }
            Spacer()
            Button {
                app.showsRide = false
                app.core.ride.stop()
            } label: {
                Text("Kész").frame(maxWidth: .infinity)
            }
            .mainButton()
        }
        .padding(24)
    }
}
