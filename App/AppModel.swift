import Network
import SwiftUI
import VeszBuszCore
import VeszBuszShared
import WidgetKit

enum AppTab: Hashable { case home, routines, ride, search }

/// Everything a tab can push.
enum Screen: Hashable {
    case stop(TransitStop)
    case trip(TripReference)
    case regionalTrip(RegionalTripReference)
    case line(TransitRoute)
    case nearby
    case planner
    case routine(id: String)
    case rideByNumber
    case vehicles(TransitRoute)
    case trains(query: String)
    case train(ActiveTrain)
}

struct TripReference: Hashable {
    var tripId: String
    var route: String
    var color: String?
    var headsign: String
    /// Where the rider is looking from.
    var stopId: String?
    /// When it calls there: tomorrow's timetable may be another one.
    var departure: Date?
}

struct RegionalTripReference: Hashable {
    var tripId: String
    var route: String
    var headsign: String
    var boardingSeconds: Int?
    var boardingStop: String?
    var boarding: Date
}

enum AppSheet: Identifiable, Hashable {
    case settings
    case viewer(token: String)
    case group(token: String)
    case invite(GroupInvite)
    case editor(RoutineDraft)

    var id: Self { self }
}

/// A short message that goes away by itself.
struct Notice: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var symbol = "checkmark.circle.fill"
}

@MainActor @Observable
final class AppModel {
    let core: AppCore
    let location: LocationService
    let notifications: Notifications
    let alerts: AlertWatcher

    var tab = AppTab.home
    /// The routine being edited has changes nobody saved.
    @ObservationIgnored var hasUnsavedRoutine = false
    var paths: [AppTab: [Screen]] = [:]
    var sheet: AppSheet?
    /// The running ride over the whole screen.
    var showsRide = false
    /// A ride has been started and its page is on its way: the button that was tapped stays as it is until it is covered.
    private(set) var isOpeningRide = false
    private(set) var isReplacingRide = false
    var notice: Notice?
    /// The stops searched for lately, nil until they are read. Kept here so that no page has to wait for them.
    private(set) var recents: [TransitStop]?
    /// Likewise: a page would show an empty star first.
    private(set) var favorites: [TransitStop] = []
    /// And the routines, nil until they are read.
    private(set) var routines: [CommutePreset]?
    private(set) var isOnline = true
    /// Whether an alert would reach the rider. Until iOS has asked, it may.
    private(set) var canNotify = true
    /// How many times the network has come back: whatever is on screen asks again at once.
    private(set) var reconnections = 0
    /// Set by the widgets and Control Center: find my ride right away.
    var wantsDetection = false
    /// A ride that iOS cut off with the app, to be asked about.
    var interrupted: RideMark?

    @ObservationIgnored private let presenter: RidePresenter
    @ObservationIgnored private let signIn = GoogleSignIn()
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var background: [Task<Void, Never>] = []
    @ObservationIgnored private var wasRiding = false
    @ObservationIgnored private let store: any KeyValueStore
    /// As it is on disk.
    @ObservationIgnored private var mark: RideMark?
    /// Found at the start, not asked about yet.
    @ObservationIgnored private var leftover: RideMark?
    private static let markKey = "running_ride"
    @ObservationIgnored private var widgetsReloaded = Date.distantPast
    /// The database could not be opened: nothing here outlives the app.
    @ObservationIgnored private let isTemporary: Bool

    init() {
        let store = DefaultsStore()
        self.store = store
        mark = store.value(Self.markKey)
        leftover = mark
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: "veszbusz.sqlite").path
        // A database that cannot be opened must not keep the departures away.
        // Signed out then, so that an empty phone is not what the server gets to hear.
        let saved = try? AppCore(config: .app, databasePath: path, cacheFolder: .cachesDirectory, store: store, secrets: Keychain(), transport: Self.transport)
        isTemporary = saved == nil
        let opened = saved ?? (try? AppCore(config: .app, databasePath: nil, store: store, secrets: MemoryStore(), transport: Self.transport))
        guard let opened else { fatalError("SQLite is part of iOS") }
        core = opened
        StopHeadings.shared.start(opened.stops)
        location = LocationService()
        notifications = Notifications()
        alerts = AlertWatcher(core: opened, notifications: notifications, store: store)
        presenter = RidePresenter(location: location, notifications: notifications)
        connect()
        if isTemporary {
            say("A mentett adatok most nem érhetők el. Szabadíts fel egy kis helyet, és indítsd újra az appot.", symbol: "externaldrive.badge.exclamationmark")
        }
    }

    private func connect() {
        let core = core
        core.connect(presenter)
        presenter.decorate = { display in
            var display = display
            display.isShared = core.share.isActive
            // Only a ride from the timetable can be taken back; a live one knows its vehicle.
            if case .riding(let ride) = core.routine.state?.phase, ride.scheduleOnly { display.canUndoBoarding = true }
            display.isRoutine = core.routine.isActive
            return display
        }
        presenter.onAlert = { [weak self] alert in
            guard let self, !canNotify, presenter.isInForeground else { return }
            say("\(alert.title). \(alert.body)", symbol: "exclamationmark.circle.fill")
        }
        presenter.onShow = { [weak self] in self?.remember(isFollowing: $0) }
        location.onFix = { core.ride.note($0) }
        core.ride.onChange { [weak self] in self?.rideChanged() }
        core.routine.onChange { [weak self] in self?.rideChanged() }

        RideActions.handler = { [weak self] action in
            switch action {
            case .stop: self?.stopRide()
            case .boarded(let tripId): await self?.board(tripId)
            case .notBoarded: core.routine.notBoarded()
            case .stopSharing: self?.stopSharing()
            case .open(let url): self?.open(url)
            }
        }
        notifications.onAnswer = { [weak self] answer in
            switch answer {
            case .followOffRoutine: Task { await self?.followOffRoutine() }
            case .ignoreOffRoutine: core.routine.ignoreOffRoutineVehicle()
            case .openRide: self?.openRide()
            case .openStop(let id): Task { await self?.openStop(id: id, name: nil) }
            }
        }

        watchNetwork()

        core.share.endLeftovers()
        background = [
            Task { [weak self] in
                for await _ in core.database.changes(.recents, .stops) {
                    self?.recents = ((try? await core.database.recents()) ?? []).map(\.stop)
                }
            },
            Task { [weak self] in
                for await _ in core.database.changes(.favorites) {
                    if let found = try? await core.database.favorites() { self?.favorites = found }
                }
            },
            Task { [weak self] in
                for await _ in core.database.changes(.presets) {
                    guard let found = try? await core.database.presets() else { continue }
                    self?.routines = found
                    if let pinned = core.pins.active, !found.contains(where: { $0.id == pinned.presetId }) { core.pins.clear() }
                }
            },
            Task { [weak self] in
                await self?.updateWidgets()
                for await _ in core.database.changes(.favorites) { await self?.updateWidgets() }
            },
        ]
    }

    private static var transport: any HTTPTransport {
        #if DEBUG
        if let bad = BadNetwork.shared { return bad }
        #endif
        return RetryingTransport(URLSessionTransport())
    }

    private func watchNetwork() {
        #if DEBUG
        if let bad = BadNetwork.shared {
            isOnline = bad.isOnline
            Task {
                while !bad.isOnline { try? await Task.sleep(for: .milliseconds(200)) }
                networkChanged(isOnline: true)
            }
            return
        }
        #endif
        network.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(isOnline: isOnline) }
        }
        network.start(queue: .main)
    }

    private func networkChanged(isOnline: Bool) {
        guard isOnline != self.isOnline else { return }
        withAnimation { self.isOnline = isOnline }
        guard isOnline else { return }
        reconnections += 1
        offerToResume()
        if core.ride.isActive { Task { await core.ride.refreshNow() } }
        Task { await catchUp() }
    }

    /// What is worth doing when the app opens or the network returns, after the departures on screen.
    private func catchUp() async {
        if await core.stops.hasStopList {
            // A few hundred kilobytes, which on a poor network would hold up everything else.
            Task {
                try? await Task.sleep(for: .seconds(5))
                await core.stops.refreshStops()
            }
        } else {
            await core.stops.refreshStops()
        }
        await core.sync.syncOnForeground()
    }

    func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            presenter.cameForward()
            core.ride.enteredForeground()
            if core.ride.isActive { Task { await core.ride.refreshNow() } }
            core.heartbeat.start()
            core.share.endLeftovers()
            offerToResume()
            tellWhyItEnded()
            // Back from the system settings, perhaps.
            Task { await checkNotifications() }
            Task {
                await catchUp()
                if core.account.isSignedIn { try? await core.friends.refresh() }
            }
        case .background:
            core.ride.enteredBackground()
            core.heartbeat.stop()
            alerts.schedule()
            Task { await core.stops.keepBoards() }
            // iOS allows only so many a day, and a glance at the app is not worth one.
            if -widgetsReloaded.timeIntervalSinceNow > 5 * 60 { reloadWidgets() }
        default: break
        }
    }

    private func updateWidgets() async {
        guard !isTemporary, let favorites = try? await core.database.favorites() else { return }
        QuickActions.update(favorites)
        guard SharedContainer.favorites != favorites else { return }
        SharedContainer.favorites = favorites
        reloadWidgets()
    }

    private func reloadWidgets() {
        widgetsReloaded = Date()
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }

    /// While a pinned plan is on screen, its times keep up with the vehicles.
    func keepPinnedFresh() async {
        while !Task.isCancelled {
            if let pinned = core.pins.active, Date().timeIntervalSince(pinned.evaluation.evaluatedAt) >= 55,
               let fresh = try? await core.pinnedRefresher.refresh(pinned.evaluation) {
                core.pins.update(pinned, evaluation: fresh)
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    // MARK: Moving around

    func push(_ screen: Screen) { paths[tab, default: []].append(screen) }

    func path(_ tab: AppTab) -> Binding<[Screen]> {
        Binding { self.paths[tab] ?? [] } set: { self.paths[tab] = $0 }
    }

    func present(_ next: AppSheet) { whenUncovered { self.sheet = next } }

    /// Closes what is on top first: two sheets cannot be up at once. The welcome of a new phone is left to
    /// end by itself; on iOS 18 a sheet that comes in its way takes both down.
    private func whenUncovered(_ show: @escaping () -> Void) {
        guard !keepsUnsavedRoutine() else { return }
        // A question and a page at once, and iOS shows neither: this one is asked when the page is closed.
        let asked = interrupted
        if let asked { (interrupted, leftover) = (nil, asked) }
        guard asked != nil || sheet != nil || showsRide || !core.preferences.onboardingDone else { return show() }
        sheet = nil
        showsRide = false
        Task {
            while !core.preferences.onboardingDone { try? await Task.sleep(for: .milliseconds(300)) }
            try? await Task.sleep(for: .milliseconds(600))
            show()
        }
    }

    /// A half made routine is not thrown away for a link or a widget.
    private func keepsUnsavedRoutine() -> Bool {
        guard hasUnsavedRoutine, case .editor = sheet else { return false }
        say("Előbb mentsd vagy vesd el a rutint.", symbol: "exclamationmark.circle.fill")
        return true
    }

    /// From a notification, the lock screen or a widget: whoever comes for the ride gets the ride, or what became of it.
    func openRide() {
        // iOS has ended the app meanwhile. They have come back for it, so there is nothing to ask.
        if !isRiding, !isOpeningRide, let left = leftover ?? interrupted, left.endsAt > Date() {
            return whenUncovered {
                self.leftover = nil
                self.tab = .ride
                let loading = Notice(text: "Járat betöltése", symbol: "arrow.clockwise")
                self.notice = loading
                Task {
                    await self.resume(left)
                    if self.notice == loading { self.notice = nil }
                }
            }
        }
        guard isRiding || core.ride.arrived != nil || core.ride.error != nil else { return tab = .ride }
        // A page that is up would keep the ride from coming up.
        if !showsRide { whenUncovered { self.showsRide = true } }
    }

    func openStop(id: String, name: String?) async {
        guard !keepsUnsavedRoutine() else { return }
        let stop = await core.stops.stop(id) ?? TransitStop(id: id, name: name ?? "Megálló", lat: 0, lon: 0)
        sheet = nil
        showsRide = false
        tab = .home
        paths[.home] = [.stop(stop)]
    }

    func open(_ url: URL) {
        if let link = AppLink(url) { return open(link) }
        if let stop = AppURL.stopId(url) {
            Task { await openStop(id: stop.id, name: stop.name) }
        } else if url == AppURL.ride {
            openRide()
        } else if url == AppURL.detect {
            if isRiding { return openRide() }
            tab = .ride
            paths[.ride] = []
            whenUncovered { self.wantsDetection = true }
            // Looking for the ride anew is an answer too.
            leftover = nil
        }
    }

    func open(_ link: AppLink) {
        switch link {
        case .share(let token): present(.viewer(token: token))
        case .group(let token): present(.group(token: token))
        case .groupInvite(let invite):
            core.share.offer(invite)
            present(.invite(invite))
        }
    }

    func say(_ text: String, symbol: String = "checkmark.circle.fill") {
        notice = Notice(text: text, symbol: symbol)
        Task {
            // A page opening or closing right now would cut VoiceOver off.
            try? await Task.sleep(for: .milliseconds(700))
            var spoken = AttributedString(text)
            spoken.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(spoken).post()
        }
    }

    func fail(_ error: any Error) {
        guard !error.isCancellation else { return }
        say(error.userMessage, symbol: "exclamationmark.triangle.fill")
    }

    // MARK: Rides

    var isRiding: Bool { core.routine.isActive || core.ride.isActive }

    func stopRide() {
        if core.routine.isActive { core.routine.stop() } else { core.ride.stop() }
    }

    /// "Felszálltam", on a departure without live data.
    func board(_ tripId: String) async {
        guard await !core.routine.confirmBoarded(tripId) else { return }
        sayNotLoaded()
        // The button is on the lock screen too.
        presenter.say("Nem sikerült, próbáld újra.")
    }

    /// "Átváltás".
    func followOffRoutine() async { if await !core.routine.followOffRoutineVehicle() { sayNotLoaded() } }

    private func sayNotLoaded() { say("Nem sikerült betölteni a járatot, próbáld újra.", symbol: "wifi.exclamationmark") }

    /// A ride that starts opens on its own page. Its bar comes after, behind that page:
    /// before it, it would flash over the button that was tapped.
    private func opening<T>(_ start: () async throws -> T) async rethrows -> T {
        isOpeningRide = true
        isReplacingRide = isRiding
        defer {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                isOpeningRide = false
            }
        }
        return try await start()
    }

    /// iOS asks only once. After a no nothing may be promised about getting off.
    func askToNotify() async {
        await notifications.authorize()
        await checkNotifications()
    }

    private func checkNotifications() async { canNotify = await Notifications.status() != .denied }

    /// Runs `start` and opens the ride when it worked.
    func follow(_ start: () async throws -> Bool) async {
        // Positions also keep the app running once the phone is locked.
        _ = await location.authorize()
        await askToNotify()
        do {
            if try await opening(start) {
                showsRide = true
                if !location.isAllowed {
                    say("Helyhozzáférés nélkül lezárt telefonon csak az utoljára ismert érkezés alapján jön jelzés.", symbol: "location.slash.fill")
                } else if location.isCoarse {
                    say("A pontos hely ki van kapcsolva, így a leszállásjelzés csak a jármű adatai alapján jön.", symbol: "location.slash.fill")
                }
            } else { say("Előbb állítsd le a futó rutint.", symbol: "info.circle.fill") }
        } catch {
            fail(error)
        }
    }

    /// Kept while something is followed, so that it can be gone on with when iOS ends the app.
    private func remember(isFollowing: Bool) {
        // Whatever is followed now, the question about the last one is over.
        if isFollowing { interrupted = nil }
        let new = isFollowing ? RideMark(ride: core.ride.isActive ? core.ride.journey : nil, routine: core.routine.state, now: Date()) : nil
        guard new != mark, isFollowing || leftover == nil else { return }
        leftover = nil
        mark = new
        store.setValue(Self.markKey, new)
    }

    /// A page was closed that the question had to wait for. Longer than one page takes to make room for the next.
    func sheetClosed() {
        guard leftover != nil else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            offerToResume()
        }
    }

    /// Asked once, at the first look after the app was cut off. Not while another ride is starting: the question
    /// would keep it from coming up.
    private func offerToResume() {
        guard let left = leftover, !isRiding, !isOpeningRide, sheet == nil, !showsRide, core.preferences.onboardingDone else { return }
        leftover = nil
        if left.endsAt > Date() { interrupted = left } else { dropInterrupted() }
    }

    func dropInterrupted() {
        interrupted = nil
        guard !isRiding else { return }
        presenter.forgetPlans()
        remember(isFollowing: false)
    }

    func resume(_ left: RideMark) async {
        interrupted = nil
        if let id = left.routineId { await startRoutine(id) } else { await follow { try await core.resume(left) } }
        // No network, perhaps. It is asked again when there is one, or at the next look.
        if !isRiding, core.ride.arrived == nil, left.endsAt > Date() { leftover = left }
    }

    func startRoutine(_ id: String) async {
        guard await location.authorize() else {
            return say("A rutin követéséhez pontos helyzet kell. A Beállításokban engedélyezheted.", symbol: "location.slash.fill")
        }
        await askToNotify()
        do {
            try await opening { try await core.routine.start(id) }
            showsRide = true
        } catch {
            fail(error)
        }
    }

    func share() async throws -> String {
        let url = try await core.share.start()
        presenter.refresh()
        return url
    }

    func stopSharing() {
        core.share.stop()
        presenter.refresh()
    }

    /// The history of a finished ride goes to the server.
    private func rideChanged() {
        if wasRiding && !isRiding { core.sync.schedulePush(); Task { await core.sync.sync(.mutation) } }
        wasRiding = isRiding
        tellWhyItEnded()
    }

    /// The ride screen tells it itself. In the background nobody would see it: it waits for the next look at the app.
    private func tellWhyItEnded() {
        guard !showsRide, presenter.isInForeground, let error = core.ride.error else { return }
        core.ride.clearError()
        say(error, symbol: "exclamationmark.triangle.fill")
    }

    // MARK: Favourites and account

    func toggleFavorite(_ stop: TransitStop) async {
        do {
            if try await core.database.isFavorite(stop.id) {
                try await core.database.removeFavorite(stop.id)
            } else {
                try await core.database.addFavorite(stop)
            }
            core.sync.schedulePush()
        } catch {
            fail(error)
        }
    }

    /// Changes favourites or routines and sends the change to the server.
    /// False when it could not be stored; the rider has been told then.
    @discardableResult
    func edit(_ change: (Database) async throws -> Void) async -> Bool {
        do {
            try await change(core.database)
            core.sync.schedulePush()
            return true
        } catch {
            fail(error)
            return false
        }
    }

    func signInWithGoogle() async {
        guard let firebase = core.config.firebase else { return }
        do {
            guard try await signIn.run(core.account, config: firebase) else { return }
            say("Sikeres bejelentkezés.")
            await core.sync.sync(.full)
            try? await core.friends.refresh()
        } catch {
            fail(error)
        }
    }
}
