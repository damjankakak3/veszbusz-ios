import CoreLocation
import MapKit
import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// From where the phone is to a stop.
struct PlannerScreen: View {
    private enum Order: String, CaseIterable {
        case arrival = "Korábbi érkezés", transfers = "Kevesebb átszállás", walking = "Kevesebb séta"
    }

    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    @State private var destination: PresetStopRef?
    @State private var plan: Loadable<RoutePlan>?
    @State private var order = Order.arrival
    @State private var isPicking = false
    @State private var hasAsked = false
    @State private var attempt = 0
    @State private var isDenied = false
    /// Where the plan starts from, in words.
    @State private var address: String?
    @State private var accuracy: Double?

    /// How exact it is matters only when it is not. On the same line: one that turns up later pushes the page down.
    private var startNote: String {
        guard let accuracy, accuracy >= 50 else { return "Indulás innen" }
        return "Indulás innen · kb. \(Int(accuracy / 10) * 10) m pontossággal"
    }

    var body: some View {
        List {
            Section {
                Place {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(startNote).font(.caption).foregroundStyle(.secondary)
                        Text(address ?? "Jelenlegi helyzet")
                    }
                } icon: {
                    SymbolTile(symbol: "location.fill", color: .blue)
                }
                Button { isPicking = true } label: {
                    HStack {
                        Place {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Úti cél").font(.caption).foregroundStyle(.secondary)
                                Text(destination?.name ?? "Válassz megállót").foregroundStyle(destination == nil ? .secondary : .primary)
                            }
                        } icon: {
                            SymbolTile(symbol: "mappin")
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if isDenied {
                Section { LocationDeniedView() }
            } else {
                results
            }
        }
        .compactPage()
        .navigationTitle("Útvonaltervezés")
        .navigationBarTitleDisplayMode(.inline)
        .settles([plan?.stage ?? -1, isDenied ? 1 : 0, address == nil ? 0 : 1, accuracy == nil ? 0 : 1])
        .settles((plan?.value?.itineraries ?? []).map(\.id))
        .settles(order)
        .refreshable { await load() }
        .task(id: "\(destination?.stopId ?? "")\(attempt)") { await load() }
        // Back from the system settings with the permission given.
        .onChange(of: app.location.isReady) { _, ready in if ready, isDenied { attempt += 1 } }
        .sheet(isPresented: $isPicking) {
            NavigationStack {
                StopPicker(title: "Úti cél", isDestination: true) { stop in
                    destination = stop
                    plan = .loading
                    // The same stop again has to load too.
                    attempt += 1
                    isPicking = false
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Mégsem") { isPicking = false } } }
            }
        }
        // Once: whoever closed it, or comes back from another tab, does not want it again.
        .task {
            guard !hasAsked else { return }
            hasAsked = true
            // Not over a page that is still sliding in.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { isPicking = true }
        }
    }

    @ViewBuilder
    private var results: some View {
        switch plan {
        case nil: EmptyView()
        case .loading:
            Section(titled: "Útvonalak keresése") {
                PlaceholderRows("Útvonalak keresése", count: 4) { index in
                    VStack(alignment: .leading, spacing: 4) {
                        PlaceholderLabel(index: index, hasBadge: false)
                        PlaceholderLabel(index: index + 1, hasEnd: false)
                    }
                }
            }
        case .failed(let message):
            FailureView(title: "Nem sikerült megtervezni", message: message, symbol: "map") { attempt += 1 }.listRowBackground(Color.clear)
            mapsButton
        case .ready(let plan) where plan.itineraries.isEmpty:
            ContentUnavailableView("Nincs jó útvonal", systemImage: "map", description: Text("Próbáld később, vagy nyisd meg a Térképekben."))
                .listRowBackground(Color.clear)
            mapsButton
        case .ready(let plan):
            let all = sorted(plan.itineraries), gone = all.filter { isGone($0) || $0.isTight(now: now) }
            if !gone.isEmpty { Section { Button("Újratervezés", systemImage: "arrow.clockwise") { attempt += 1 } } }
            Section {
                // What has left, or leaves before one gets there, cannot be the first advice.
                ForEach(all.filter { !gone.contains($0) } + gone) { itinerary in
                    DisclosureGroup { ItineraryLegs(itinerary: itinerary) } label: { ItineraryRow(itinerary: itinerary) }
                }
            } header: {
                HStack {
                    Text("\(plan.itineraries.count) útvonal")
                    Spacer()
                    if plan.itineraries.count > 1 {
                        Menu {
                            Picker("Sorrend", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        } label: {
                            Label(order.rawValue, systemImage: "arrow.up.arrow.down").font(.footnote).reachable(14)
                        }
                    }
                }
                .textCase(nil)
            } footer: {
                Text("Frissítve: \(Budapest.clock(plan.generatedAt))")
            }
            mapsButton
        }
    }

    private var mapsButton: some View {
        Section {
            Button("Megnyitás a Térképekben", systemImage: "arrow.up.forward.app") {
                guard let to = destination, to.hasCoordinates else { return }
                let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: to.lat, longitude: to.lon)))
                item.name = to.name
                item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeTransit])
            }
        }
    }

    private func isGone(_ itinerary: PlannedItinerary) -> Bool { itinerary.hint(now: now) == .gone }

    private func sorted(_ all: [PlannedItinerary]) -> [PlannedItinerary] {
        all.sorted { a, b in
            switch order {
            // Of those arriving together, the simpler one, then the one leaving later.
            case .arrival: (a.endTime, a.transfers, b.startTime) < (b.endTime, b.transfers, a.startTime)
            case .transfers: (a.transfers, a.endTime) < (b.transfers, b.endTime)
            case .walking: (a.walkMeters, a.endTime) < (b.walkMeters, b.endTime)
            }
        }
    }

    private func load() async {
        guard let destination else { return }
        if plan?.value == nil { plan = .loading }
        guard await app.location.authorize() else { return isDenied = true }
        isDenied = false
        do {
            guard let here = await app.location.current(maxAge: 30) else {
                throw APIError.rejected("Nem sikerült meghatározni a helyzetet. Próbáld újra a szabad ég alatt.")
            }
            guard here.accuracyMeters.map({ $0 <= 100 }) ?? true else {
                throw APIError.rejected("A helyzet most túl pontatlan a tervezéshez. Menj nyíltabb helyre, és próbáld újra.")
            }
            accuracy = here.accuracyMeters
            Task { address = await Self.address(here) ?? address }
            let found = try await app.core.backend.plan(from: GeoPt(lat: here.lat, lon: here.lon), to: destination.stopId)
            // Pulling down is not stopped by picking another stop: its answer is for the earlier one.
            if !Task.isCancelled, self.destination?.stopId == destination.stopId { plan = .ready(found) }
        } catch {
            guard !Task.isCancelled, self.destination?.stopId == destination.stopId else { return }
            // The earlier plan stays, but it is not a new one.
            if plan?.value != nil { app.fail(error) }
            var next = plan ?? .loading
            next.fail(error)
            plan = next
        }
    }

    /// "Rákóczi út 42.", or nothing when Apple has no answer.
    private static func address(_ here: Fix) async -> String? {
        let place = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: here.lat, longitude: here.lon)).first
        return place?.name
    }
}

private extension PlannedItinerary {
    func hint(now: Date) -> DepartureHint { DepartureHint(start: startTime, now: now, boarding: transitLegs.first?.departure) }

    /// The walk to the first stop.
    var walkSeconds: Int { legs.prefix { !$0.isTransit }.reduce(0) { $0 + $1.durationSeconds } }

    /// Only for those who run: the walk takes a good deal longer than what is left.
    func isTight(now: Date) -> Bool {
        guard case .boarding = hint(now: now), let boarding = transitLegs.first?.departure else { return false }
        return boarding.timeIntervalSince(now) < Double(walkSeconds) * 0.8
    }
}

/// Rounded up: neither a walk nor a ride is promised shorter than it is.
private func minutesUp(_ seconds: Int) -> Int { max(1, (seconds + 59) / 60) }
private func duration(_ seconds: Int) -> String { JourneyFormat.minutes(minutesUp(seconds)) }

private struct ItineraryRow: View {
    @Environment(\.now) private var now
    let itinerary: PlannedItinerary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EndsRow(alignment: .firstTextBaseline) {
                Text("\(Budapest.clock(itinerary.startTime)) → \(Budapest.clock(itinerary.endTime))").font(.headline).monospacedDigit()
            } trailing: {
                Text(duration(itinerary.durationSeconds)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                if state != .later { Text(hint).fontWeight(.semibold).foregroundStyle(hintColor) }
                if let first = itinerary.transitLegs.first {
                    Text("Felszállás \(Budapest.clock(first.departure)), \(first.from.name)").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            chain
            if itinerary.alertCount > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        if itinerary.alertSummaries.isEmpty { Text("Forgalmi változás az úton") }
                        ForEach(itinerary.alertSummaries.prefix(2), id: \.self) { Text($0).lineLimit(2) }
                        if !itinerary.alertSummaries.isEmpty, itinerary.alertCount > 2 { Text("és még \(itinerary.alertCount - 2)") }
                    }
                }
                .font(.caption).foregroundStyle(ArrivalStatus.slightDelay.color)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Walks and lines in the order they come.
    private var chain: some View {
        BadgeFlow(spacing: 6) {
            ForEach(Array(itinerary.shownLegs(minWalkMeters: 100).enumerated()), id: \.offset) { _, leg in
                if leg.isTransit {
                    RouteBadge(leg.routeShortName ?? "?", color: leg.routeColor, size: .small)
                } else {
                    HStack(spacing: 2) {
                        Image(systemName: "figure.walk")
                        Text("\(minutesUp(leg.durationSeconds)) p").monospacedDigit()
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Séta \(duration(leg.durationSeconds))")
                }
            }
        }
    }

    private var state: DepartureHint { itinerary.hint(now: now) }

    private var hint: String {
        switch state {
        case .gone: "Ezt már nem lehet elérni"
        case .now: "Indulj most"
        case .later: "Később indul"
        case .inMinutes(let minutes): "Indulj \(minutes) perc múlva"
        case .boarding(let minutes):
            (minutes == 0 ? "Indul a járat" : "A járat \(minutes) perc múlva indul")
                + (itinerary.isTight(now: now) ? ", a séta \(duration(itinerary.walkSeconds))" : "")
        }
    }

    private var hintColor: Color {
        switch state {
        case .gone: .secondary
        case .now, .boarding: ArrivalStatus.slightDelay.color
        case .inMinutes(let minutes) where minutes <= 3: ArrivalStatus.slightDelay.color
        default: .brand
        }
    }
}

/// The way in detail, along one line like the stops of a trip.
private struct ItineraryLegs: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    let itinerary: PlannedItinerary
    @ScaledMetric private var rail = 20.0
    @ScaledMetric private var center = 11.0

    var body: some View {
        let legs = itinerary.shownLegs()
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(legs.enumerated()), id: \.offset) { index, leg in
                entry(color: color(leg) ?? .secondary, isFilled: leg.isTransit, before: index == 0 ? .none : .leg(color(legs[index - 1])), after: .leg(color(leg))) {
                    if leg.isTransit {
                        // A walk does not say where it starts.
                        let next = index + 1 < legs.count ? (legs[index + 1].isTransit ? legs[index + 1].from.name : nil) : itinerary.legs.last?.to.name
                        ride(leg, isTransfer: legs.prefix(index).contains(where: \.isTransit), nextName: next)
                    } else {
                        walk(leg)
                    }
                }
            }
            entry(color: .brand, isFilled: true, before: legs.last.map { .leg(color($0)) } ?? .none, after: .none) {
                HStack(alignment: .firstTextBaseline) {
                    Text(itinerary.legs.last?.to.name ?? "Cél").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    clock(itinerary.endTime)
                }
                Text("Érkezés").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    private func color(_ leg: PlannedLeg) -> Color? {
        leg.isTransit ? RouteTint.color(RouteColors.hex(leg.routeShortName ?? "", api: leg.routeColor), scheme) : nil
    }

    private func ride(_ leg: PlannedLeg, isTransfer: Bool, nextName: String?) -> some View {
        Group {
            if isTransfer { Text("Átszállás").font(.caption).foregroundStyle(.secondary) }
            HStack(alignment: .firstTextBaseline) {
                Text(leg.from.name).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                clock(leg.departure)
            }
            HStack(spacing: 7) {
                RouteBadge(leg.routeShortName ?? "?", color: leg.routeColor, size: .small)
                Text(leg.headsign?.headsignEnd ?? "").font(.subheadline).lineLimit(1)
            }
            .padding(.vertical, 1)
            // Named only if the line below does not name it.
            Text("\(leg.stopCount) megálló, \(duration(leg.durationSeconds))" + (nextName == leg.to.name ? "" : ", leszállás: \(leg.to.name)"))
                .font(.caption).foregroundStyle(.secondary)
            if !leg.from.stopId.isEmpty {
                Button {
                    app.push(.stop(TransitStop(id: leg.from.stopId, name: leg.from.name, lat: leg.from.lat, lon: leg.from.lon)))
                } label: {
                    Text("Indulások innen").reachable(14)
                }
                .font(.caption.weight(.semibold)).buttonStyle(.borderless).padding(.top, 2)
            }
        }
    }

    private func walk(_ leg: PlannedLeg) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label("Séta \(duration(leg.durationSeconds))\(leg.distanceMeters.map { ", \(formatMeters(Double($0)))" } ?? "")", systemImage: "figure.walk")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            clock(leg.departure)
        }
    }

    private func clock(_ time: Date) -> some View {
        Text(Budapest.clock(time)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
    }

    /// The line on one side of a dot: solid in the vehicle's colour, dotted on foot.
    private enum Line { case none, leg(Color?) }

    private func entry(color: Color, isFilled: Bool, before: Line, after: Line, @ViewBuilder content: () -> some View) -> some View {
        var isLast = false
        if case .none = after { isLast = true }
        return VStack(alignment: .leading, spacing: 2, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, isLast ? 4 : 18)
            .padding(.leading, rail + 10)
            .background(alignment: .topLeading) {
                Canvas { @Sendable [center] context, size in
                    let middle = CGPoint(x: size.width / 2, y: center)
                    Self.draw(before, from: 0, to: middle.y - 7, x: middle.x, in: context)
                    Self.draw(after, from: middle.y + 7, to: size.height, x: middle.x, in: context)
                    let dot = Path(ellipseIn: CGRect(x: middle.x - 5, y: middle.y - 5, width: 10, height: 10))
                    if isFilled { context.fill(dot, with: .color(color)) } else { context.stroke(dot, with: .color(color), lineWidth: 2) }
                }
                .frame(width: rail)
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
    }

    private nonisolated static func draw(_ line: Line, from top: Double, to bottom: Double, x: Double, in context: GraphicsContext) {
        guard case .leg(let color) = line, bottom > top else { return }
        if let color {
            var path = Path()
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: x, y: bottom))
            context.stroke(path, with: .color(color), lineWidth: 3)
        } else {
            for y in stride(from: top + 3, to: bottom, by: 7) {
                context.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(.secondary.opacity(0.6)))
            }
        }
    }
}

/// An icon with two lines beside it, at every text size.
private struct Place<Content: View, Icon: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 14) {
            icon
            content
        }
    }
}
