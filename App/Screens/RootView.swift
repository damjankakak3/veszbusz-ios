import SwiftUI
import VeszBuszCore
import VeszBuszShared

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Namespace private var transition

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            Tab("Kezdőlap", systemImage: "house.fill", value: AppTab.home) { stack(.home) { HomeScreen() } }
            Tab("Rutinok", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill", value: AppTab.routines) {
                stack(.routines) { RoutineListScreen() }
            }
            Tab("Úton", systemImage: "bus.fill", value: AppTab.ride) { stack(.ride) { FindRideScreen() } }
            Tab("Keresés", systemImage: "magnifyingglass", value: AppTab.search, role: .search) { stack(.search) { SearchScreen() } }
        }
        .environment(\.isCovered, app.showsRide)
        .modifier(MiniRideAccessory(transition: transition))
        .modifier(SearchTab())
        .modifier(RideFeedback())
        .fullScreenCover(isPresented: $app.showsRide) {
            RideScreen().navigationTransition(.zoom(sourceID: MiniRide.transitionId, in: transition))
        }
        .sheet(item: $app.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsScreen()
                case .viewer(let token): ViewerScreen(token: token)
                case .group(let token): GroupScreen(token: token)
                case .invite(let invite): GroupInviteScreen(invite: invite)
                case .editor(let draft): RoutineEditScreen(draft: draft)
                }
            }
            .notices(isOpen: app.sheet != nil)
        }
        .onChange(of: app.sheet == nil) { _, isClosed in if isClosed { app.sheetClosed() } }
        .fullScreenCover(isPresented: .constant(!app.core.preferences.onboardingDone)) { WelcomeScreen() }
        .alert(
            "Folytatod a követést?", isPresented: Binding { app.interrupted != nil } set: { if !$0 { app.interrupted = nil } },
            presenting: app.interrupted
        ) { left in
            Button("Folytatás") { Task { await app.resume(left) } }
            Button("Nem", role: .cancel) { app.dropInterrupted() }
        } message: { left in
            Text("\([left.name, left.destination].compactMap { $0 }.joined(separator: " · "))\nAz app útközben leállt.")
        }
        .notices()
        .sensoryFeedback(trigger: app.notice) { _, new in
            new.map { $0.symbol.hasPrefix("exclamation") ? .error : .success }
        }
    }

    private func stack(_ tab: AppTab, @ViewBuilder root: () -> some View) -> some View {
        NavigationStack(path: app.path(tab)) { root().aboveMiniRide().groupedBackground().screens() }
            .modifier(MiniRideInset(transition: transition))
    }
}

/// iOS 27 keeps the search tab in line with the others and hides its field.
/// This gives it its own circle again, and tapping it opens the field at once.
private struct SearchTab: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.tabViewSearchActivation(.searchTabSelection) } else { content }
    }
}

/// Felt in the hand: on board, and there. On its own, because a ride changes every few seconds.
private struct RideFeedback: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.success, trigger: app.core.ride.journey?.tripId) { old, new in new != nil && new != old }
            .sensoryFeedback(.success, trigger: hasArrived) { _, new in new }
    }

    private var hasArrived: Bool {
        if case .arrived = app.core.routine.state?.phase { true } else { app.core.ride.arrived != nil }
    }
}

// MARK: - The running ride above the tab bar

/// From iOS 26.1 the tab bar carries the ride in its own glass.
private struct MiniRideAccessory: ViewModifier {
    @Environment(AppModel.self) private var app
    let transition: Namespace.ID
    /// The bar is there, and what is on it can be seen. It empties a moment before it goes.
    @State private var isUp = false
    @State private var isShown = false
    @State private var leaving: Task<Void, Never>?

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabViewBottomAccessory(isEnabled: isUp) { MiniRide(transition: transition).comesAndGoes(isShown) }
                .tabBarMinimizeBehavior(.onScrollDown)
                // On its own, after the change of tab: that one is not animated, and would take the bar along.
                .onChange(of: app.showsMiniRide, initial: true) { _, shows in
                    leaving?.cancel()
                    isShown = shows
                    if shows { return withAnimation(.smooth(duration: 0.4)) { isUp = true } }
                    leaving = Task {
                        guard (try? await Task.sleep(for: .milliseconds(180))) != nil else { return }
                        withAnimation(.smooth(duration: 0.3)) { isUp = false }
                    }
                }
        } else {
            content
        }
    }
}

private extension View {
    func comesAndGoes(_ isShown: Bool) -> some View { modifier(ComesAndGoes(isShown: isShown)) }
}

/// Rises into its place and fades away from it. The tab bar keeps what it carries in a page of its own,
/// so the animation has to start in there.
private struct ComesAndGoes: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    let isShown: Bool
    @State private var isIn = false

    func body(content: Content) -> some View {
        let isVisible = isShown && isIn, moves = !isVisible && !reducesMotion
        content
            .opacity(isVisible ? 1 : 0)
            .scaleEffect(moves ? 0.94 : 1)
            .offset(y: moves ? 10 : 0)
            .blur(radius: moves ? 3 : 0)
            .animation(isVisible ? .smooth(duration: 0.4) : .smooth(duration: 0.18), value: isVisible)
            // Never taken back: the tab bar may move it to another place, and an empty bar would be left.
            .onAppear { isIn = true }
    }
}

/// Before that it floats over each tab. A navigation stack keeps an inset to itself, so the pages hear of the height.
private struct MiniRideInset: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var height = 0.0
    let transition: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
        } else {
            content
                .environment(\.miniRideHeight, app.showsMiniRide ? height : 0)
                .overlay(alignment: .bottom) {
                    if app.showsMiniRide {
                        MiniRide(transition: transition)
                            .padding(.vertical, 8)
                            .glass(.capsule)
                            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 8)
                            .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy, value: app.showsMiniRide)
        }
    }
}

struct MiniRide: View {
    static let transitionId = "ride"

    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let transition: Namespace.ID
    /// Stays on it while it goes: a ride that was stopped has not arrived.
    @State private var last: RideDisplay?

    var body: some View {
        Button { app.showsRide = true } label: {
            HStack(spacing: 10) {
                if let display {
                    lead(display)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(display.title).font(.subheadline.weight(.semibold))
                        Text(line(display)).font(.caption).foregroundStyle(Color(.secondaryLabel))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if let arrival = display.arrival {
                        MinutesLabel(arrival, now: now, live: true, font: .subheadline)
                    } else if let next = display.departures.first {
                        MinutesLabel(next.time, now: now, live: next.live, font: .subheadline)
                    }
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brand)
                    Text("Megérkeztél").font(.subheadline.weight(.semibold))
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The bar it sits in has a fixed height, like the tab bar under it.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .matchedTransitionSource(id: Self.transitionId, in: transition)
        .onChange(of: app.rideDisplay(now: now), initial: true) { _, display in if let display { last = display } }
        .accessibilityHint("Megnyitja a követést")
    }

    @ViewBuilder
    private func lead(_ display: RideDisplay) -> some View {
        if let badge = display.badge ?? display.departures.first?.badge {
            RouteBadge(badge, size: .small)
        } else {
            Image(systemName: "location.fill").foregroundStyle(Color.brand)
        }
    }

    private func line(_ display: RideDisplay) -> String {
        guard let stops = display.stopsRemaining else { return display.detail }
        let left = stops == 1 ? "a következő megálló" : "\(stops) megálló"
        return display.stale ? "\(left) · nincs friss adat" : left
    }

    private var display: RideDisplay? { app.rideDisplay(now: now) ?? (app.isRiding ? nil : last) }
}

extension AppModel {
    /// The first page of "Úton" has the same ride on top.
    var showsMiniRide: Bool { isRiding && (!isOpeningRide || isReplacingRide) && !(tab == .ride && (paths[.ride] ?? []).isEmpty) }

    /// The running ride in short, nil after arriving.
    func rideDisplay(now: Date) -> RideDisplay? {
        if let journey = core.ride.journey, core.ride.isActive {
            return RideDisplay(journey, boardIndex: core.ride.boardIndex, stale: core.ride.isStale)
        }
        return core.routine.state?.display(now: now)
    }
}
