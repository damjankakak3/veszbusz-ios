import SwiftUI
import VeszBuszCore
import VeszBuszShared

extension View {
    /// Runs `action` while the screen is shown and the app is not in the
    /// background, and again whenever `id` changes.
    func whileVisible(_ id: some Hashable = 0, _ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(WhileVisible(id: AnyHashable(id), action: action))
    }

    /// What comes with a page is simply there. What arrives a moment later, or takes its place, fades in
    /// and pushes the rest away softly, whenever `value` changes.
    func settles(_ value: some Equatable) -> some View { modifier(Settles(value: value)) }

    /// Where `Screen`s lead in every tab.
    func screens() -> some View {
        navigationDestination(for: Screen.self) { screen in
            Group {
                switch screen {
                case .stop(let stop): StopScreen(stop: stop)
                case .trip(let trip): TripScreen(trip: trip)
                case .regionalTrip(let trip): RegionalTripScreen(trip: trip)
                case .line(let route): LineScreen(route: route)
                case .nearby: NearbyScreen()
                case .planner: PlannerScreen()
                case .routine(let id): RoutineRunScreen(id: id)
                case .rideByNumber: RideByNumberScreen()
                case .vehicles(let route): LineVehiclesScreen(route: route)
                case .trains(let query): TrainListScreen(query: query)
                case .train(let train): TrainScreen(train: train)
                }
            }
            .aboveMiniRide()
            .groupedBackground()
            // Another stop at the same depth is another page, not the old one with a new name.
            .id(screen)
        }
    }

    /// The end of the page, and a button standing there, stay clear of the running ride.
    func aboveMiniRide() -> some View { modifier(AboveMiniRide()) }

    /// The colour behind lists, also where a screen has nothing to list.
    func groupedBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .all)
    }

    /// Shows the app's short messages over this screen. One that is closing leaves them to the page under it.
    func notices(isOpen: Bool = true) -> some View { modifier(Notices(isOpen: isOpen)) }

    /// A button over the end of a list, which fades out behind it.
    @ViewBuilder
    func bottomBar(@ViewBuilder _ bar: () -> some View) -> some View {
        let bar = BarWidth(bar: bar())
        if #available(iOS 26, *) { safeAreaBar(edge: .bottom) { bar } } else { safeAreaInset(edge: .bottom) { bar } }
    }

    /// For a list under an inline title: the system leaves a card's height empty above it,
    /// and nearly as much between two sections.
    func compactPage() -> some View {
        contentMargins(.top, 8, for: .scrollContent).listSectionSpacing(18)
    }

    /// An inline title with a second line under it. A space keeps the place of one that is still to come.
    @ViewBuilder
    func titles(_ title: String, _ subtitle: String?, isCentered: Bool = false) -> some View {
        // The system's own subtitle moves the title when it changes. From the left nothing moves;
        // before iOS 26 the name of the page before stands there, and the title belongs in the middle.
        let isLeading = if #available(iOS 26, *) { !isCentered } else { false }
        navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbar {
            ToolbarItem(placement: .principal) {
                VStack(alignment: isLeading ? .leading : .center, spacing: 0) {
                    Text(title).font(.headline)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                .frame(maxWidth: isLeading ? .infinity : nil, alignment: .leading)
            }
        }
    }

    /// A button's words with a wheel in their place while it works. Beside them it would push them aside.
    func busy(_ isBusy: Bool) -> some View { opacity(isBusy ? 0 : 1).overlay { if isBusy { ProgressView() } } }

    /// A plain grouped surface, for what stands outside a list.
    func card() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

private struct AboveMiniRide: ViewModifier {
    @Environment(\.miniRideHeight) private var height

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) { content } else { content.safeAreaPadding(.bottom, height) }
    }
}

private struct WhileVisible: ViewModifier {
    struct Key: Hashable { var id: AnyHashable, active: Bool, reconnections: Int }

    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @Environment(\.isCovered) private var isCovered
    let id: AnyHashable
    let action: @MainActor () async -> Void

    func body(content: Content) -> some View {
        let isActive = phase != .background && !isCovered
        return content.task(id: Key(id: id, active: isActive, reconnections: app.reconnections)) {
            if isActive { await action() }
        }
    }
}

private struct Settles<Value: Equatable>: ViewModifier {
    let value: Value
    /// Not while the page itself is still sliding in.
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .animation(isOpen ? .smooth(duration: 0.3) : nil, value: value)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                isOpen = true
            }
    }
}

private struct Notices: ViewModifier {
    @Environment(AppModel.self) private var app
    let isOpen: Bool

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if isOpen, let notice = app.notice {
                Label(notice.text, systemImage: notice.symbol)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glass(.rect(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.notice = nil }
                    .task(id: notice.id) {
                        // Long enough to read it.
                        try? await Task.sleep(for: .seconds(max(4, Double(notice.text.count) / 14)))
                        if !Task.isCancelled { app.notice = nil }
                    }
            }
        }
        .animation(.snappy, value: app.notice)
    }
}

/// What a screen shows until its data arrives, or instead of it.
enum Loadable<Value> {
    case loading
    case failed(String)
    case ready(Value)

    var value: Value? { if case .ready(let value) = self { value } else { nil } }

    /// Which of the three it is, whatever is in it.
    var stage: Int {
        switch self {
        case .loading: 0
        case .failed: 1
        case .ready: 2
        }
    }

    /// Keeps showing old data when a refresh fails.
    mutating func fail(_ error: any Error) {
        guard value == nil, !error.isCancellation else { return }
        self = .failed(error.userMessage)
    }
}

struct FailureView: View {
    @Environment(AppModel.self) private var app
    let title: String
    let message: String
    var symbol = "wifi.exclamationmark"
    let retry: @MainActor () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            BusyButton("Újra", action: retry).sideButton()
        }
        .onChange(of: app.reconnections) { Task { await retry() } }
    }
}

/// Asks for something over the network, and shows that it is at it.
struct BusyButton: View {
    private let title: String
    private let action: @MainActor () async -> Void
    @State private var isBusy = false

    init(_ title: String, action: @escaping @MainActor () async -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button {
            isBusy = true
            Task {
                await action()
                isBusy = false
            }
        } label: {
            Text(title).busy(isBusy)
        }
        .disabled(isBusy)
    }
}

extension EnvironmentValues {
    /// Under the ride page: still there, but nobody sees it.
    @Entry var isCovered = false
    /// What the running ride covers at the bottom of a page, before the tab bar carries it.
    @Entry var miniRideHeight = 0.0
}

/// A quiet line under the title: no connection, old data.
struct OfflineRow: View {
    /// When the departures below arrived.
    var loadedAt: Date?

    var body: some View {
        Label(loadedAt.map { "Nincs internet. Utolsó frissítés: \(Budapest.clock($0))" } ?? "Nincs internetkapcsolat.", systemImage: "wifi.slash")
            .labelStyle(.note)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .listRowSeparator(.hidden)
    }
}

/// The same where only the last refresh failed.
struct StaleRow: View {
    var body: some View {
        Label("Nem friss adat.", systemImage: "wifi.exclamationmark").labelStyle(.note)
            .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

/// Icon in a coloured rounded square, as in the Settings app.
struct SymbolTile: View {
    let symbol: String
    var color = Color.brandFill

    var body: some View {
        // Wide symbols shrink to stay inside.
        ViewThatFits(in: .horizontal) {
            image(15)
            image(12)
            image(9)
        }
        .foregroundStyle(.white)
        .frame(width: 23)
        .frame(width: 30, height: 30)
        .background(color.gradient, in: .rect(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    private func image(_ size: Double) -> some View { Image(systemName: symbol).font(.system(size: size, weight: .semibold)) }
}

/// Icon, title and a line under it. `Label` would drop the second line below
/// the icon at large text sizes.
struct TileRow: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: symbol)
            Text(title)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

extension RouteType {
    var symbol: String {
        switch self {
        case .tram: "tram.fill"
        case .metro: "tram.fill.tunnel"
        case .rail: "train.side.front.car"
        case .ferry: "ferry.fill"
        case .funicular, .cableTram, .aerialLift: "cablecar.fill"
        default: "bus.fill"
        }
    }

    var name: String {
        switch self {
        case .bus: "Busz"
        case .tram: "Villamos"
        case .trolleybus: "Troli"
        case .metro: "Metró"
        case .rail: "Vonat"
        case .ferry: "Hajó"
        default: "Járat"
        }
    }
}

extension TransitRoute {
    var kindName: String { type == .rail && shortName.uppercased().hasPrefix("H") ? "HÉV" : type.name }
}

/// "Késés: 3 perc" and the like, with its colour.
struct DelayText: View {
    let minutes: Int?
    /// No live data behind it.
    var scheduled = false

    static func words(_ minutes: Int?, scheduled: Bool = false) -> String {
        guard let minutes, !scheduled else { return "Csak menetrend" }
        return minutes >= 1 ? "\(minutes) perc késés" : minutes <= -1 ? "\(-minutes) perccel korábban" : "Időben"
    }

    static func status(_ minutes: Int?, scheduled: Bool = false) -> ArrivalStatus {
        ArrivalStatus(delaySeconds: scheduled ? nil : minutes.map { $0 * 60 + ($0 > 0 ? 1 : $0 < 0 ? -1 : 0) })
    }

    var body: some View {
        Text(Self.words(minutes, scheduled: scheduled))
            .foregroundStyle(Self.status(minutes, scheduled: scheduled).color)
    }
}

/// iOS 18 would shout it in capitals, and only the header itself can refuse.
struct SectionTitle: View {
    let title: String

    var body: some View { Text(title).textCase(nil) }
}

extension Section where Parent == SectionTitle, Content: View, Footer == EmptyView {
    init(titled title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SectionTitle(title: title) })
    }
}

extension String {
    /// "Budapest-Keleti → Budapest-Nyugati", broken after the arrow and never inside a name.
    static func way(_ from: String, _ to: String) -> String {
        "\(from)\u{00A0}→ \(to)".replacingOccurrences(of: "-", with: "\u{2011}")
    }
}

/// Starts following a vehicle from its own page, at the bottom of it.
struct FollowButton: View {
    @Environment(AppModel.self) private var app
    let vehicle: TrackedVehicle
    @State private var isStarting = false

    private var isBusy: Bool { isStarting || app.isOpeningRide }
    private var isFollowed: Bool { !app.isOpeningRide && app.core.ride.isActive && app.core.ride.journey?.tripId == vehicle.tripId }

    var body: some View {
        // The running ride stands right below and leads to the same place.
        if !(isFollowed && app.showsMiniRide) {
            Button {
                if isFollowed { return app.showsRide = true }
                isStarting = true
                Task {
                    await app.follow { try await app.core.follow(vehicle) }
                    isStarting = false
                }
            } label: {
                Text(isFollowed ? "Vissza a követéshez" : "Követés indítása").busy(isBusy).frame(maxWidth: .infinity)
            }
            .mainButton()
            .disabled(isBusy)
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
    }
}

/// Opens a web page over the app where the system can, instead of leaving for the browser.
struct WebLink: View {
    @Environment(\.openURL) private var openURL
    let title: String
    let url: URL

    var body: some View {
        Button {
            if #available(iOS 26, *) { openURL(url, prefersInApp: true) } else { openURL(url) }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.forward").imageScale(.small)
            }
            .reachable(13)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.brand)
        .accessibilityAddTraits(.isLink)
        .accessibilityRemoveTraits(.isButton)
    }
}

/// A small remark in a list: there the system would push the text out to the column of big icons.
struct NoteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == NoteLabelStyle {
    static var note: NoteLabelStyle { NoteLabelStyle() }
}

extension ServiceAlert {
    var title: String { summary.isEmpty ? "Járatinformáció" : summary }
}

/// Service alerts, closed to their title until tapped.
struct AlertsRow: View {
    let alerts: [ServiceAlert]
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.now) private var now

    var body: some View {
        // Outside a list the label would be centred and take the tint.
        Group {
            if alerts.count > 1 || alerts.contains(where: hasDetails) { group } else { label }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(Color.primary)
    }

    private func hasDetails(_ alert: ServiceAlert) -> Bool {
        !alert.description.isEmpty || alert.url.flatMap(URL.init(string:)) != nil
            || Wording.validity(from: alert.activeFrom, to: alert.activeTo, now: now) != nil
    }

    private var group: some View {
        DisclosureGroup {
            ForEach(alerts) { alert in
                VStack(alignment: .leading, spacing: 4) {
                    if alerts.count > 1 { Text(alert.title).font(.subheadline.weight(.semibold)) }
                    if !alert.description.isEmpty { Text(alert.description).font(.footnote).foregroundStyle(.secondary) }
                    if let validity = Wording.validity(from: alert.activeFrom, to: alert.activeTo, now: now) {
                        Text(validity.startingWithCapital).font(.footnote.weight(.medium))
                    }
                    if let link = alert.url.flatMap(URL.init(string:)) { WebLink(title: "További információ", url: link).font(.footnote) }
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            label
        }
    }

    @ViewBuilder private var label: some View {
        // A list wraps large text around the icon, which breaks two texts under each other.
        if textSize.isAccessibilitySize { plainLabel.labelStyle(.note) } else { plainLabel }
    }

    private var plainLabel: some View {
        Label {
            // The same open and closed: words that come and go here flicker under the finger.
            Text(alerts.count == 1 ? alerts[0].title : "\(alerts.count) járatinformáció").font(.subheadline.weight(.medium)).accessibilityIdentifier("alerts")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(ArrivalStatus.slightDelay.color)
        }
    }
}

/// On a phone lying on its side a button from edge to edge would hide half of the page.
private struct BarWidth<Bar: View>: View {
    let bar: Bar
    @Environment(\.verticalSizeClass) private var height

    var body: some View { bar.frame(maxWidth: height == .compact ? 360 : .infinity) }
}

func formatMeters(_ meters: Double) -> String {
    meters < 995 ? "\(max(10, Int((meters / 10).rounded()) * 10)) m" : "\(JourneyFormat.distanceKm(meters)) km"
}

extension TransitStop {
    /// Name without the code, or the rider's own name.
    var title: String { customName ?? name }

    /// "F01169". Some lists carry long internal ids instead, which say nothing.
    var shortCode: String? { code.flatMap { $0.count <= 8 ? $0 : nil } }

    /// Which way its vehicles go, or the town of a stop outside Budapest. Both ends of its lines until that is known.
    @MainActor var whereabouts: String? {
        if isScheduledV2StopId(id) { return direction.flatMap { $0.isEmpty ? nil : $0 } }
        return headingText(StopHeadings.shared.known[id]) ?? formatStopDirectionText(direction, maxParts: 3).map { "\($0) felé" }
    }

    /// Directions first, the lines that stop there when FUTÁR gives none.
    @MainActor var detail: String? {
        whereabouts ?? (routeShortNames.isEmpty ? shortCode : routeShortNames.prefix(6).joined(separator: ", "))
    }
}
