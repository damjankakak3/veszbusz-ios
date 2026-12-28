import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// A running routine between two rides: what to catch, from where, and when it
/// gets there.
struct RoutineRideView: View {
    @Environment(AppModel.self) private var app
    let state: RoutineTrackingState
    @State private var asksToStop = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if case .arrived(let stop, let at) = state.phase {
                        arrived(stop, at)
                    } else {
                        PendingInviteCard()
                        GroupTripCard()
                        notes
                        RoutinePhaseCard(state: state)
                        RoutineGoalCard(state: state)
                        if !state.ridden.isEmpty { RiddenCard(rides: state.ridden) }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .settles([
                state.offRoutine == nil, state.alightingUnconfirmed, state.rideLost == nil, state.noLocation, app.location.isReady,
                state.evaluation?.best == nil, app.core.share.group == nil, app.core.share.pendingInvite == nil,
            ])
            .navigationTitle(state.preset.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Összecsukás", systemImage: "chevron.down") { app.showsRide = false }
                }
                if !isArrived {
                    ToolbarItem(placement: .topBarTrailing) { LiveShareButton(isInToolbar: true) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Rutin leállítása", systemImage: "stop.fill", role: .destructive) { asksToStop = true }
                            .tint(.red)
                            .confirmationDialog("Leállítod a rutint?", isPresented: $asksToStop, titleVisibility: .visible) {
                                Button("Rutin leállítása", role: .destructive) {
                                    app.showsRide = false
                                    app.stopRide()
                                }
                            }
                    }
                }
            }
            .bottomBar {
                if isArrived {
                    Button {
                        app.showsRide = false
                        app.core.routine.dismissArrived()
                    } label: {
                        Text("Kész").frame(maxWidth: .infinity)
                    }
                    .mainButton()
                    .padding(16)
                }
            }
        }
    }

    private var isArrived: Bool { if case .arrived = state.phase { true } else { false } }

    @ViewBuilder
    private var notes: some View {
        if let vehicle = state.offRoutine { OffRoutineCard(vehicle: vehicle) }
        if state.alightingUnconfirmed {
            AlightCard(text: "A jármű követése megszakadt a leszállóhely után. Ha leszálltál, erősítsd meg, és a rutin megy tovább.", canStay: true)
        } else if let lost = state.rideLost {
            NoteCard(title: "Megszakadt a járat követése", text: lost, symbol: "location.slash") {
                Button("Rendben") { app.core.routine.dismissRideLost() }.sideButton()
            }
        }
        if !app.location.isReady {
            NoteCard(
                title: "Nincs pontos helyzet", text: "A fel- és leszállás felismeréséhez pontos helyhozzáférés kell.",
                symbol: "location.slash"
            ) { AppSettingsButton().sideButton() }
        } else if state.noLocation {
            NoteCard(
                title: "Pontatlan helyzet", text: "Nincs elég pontos helyadat, így a felszállás nem látszik.", symbol: "location.slash"
            ) { EmptyView() }
        }
    }

    private func arrived(_ stop: PresetStopRef, _ at: Date) -> some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Color.brand)
                    .symbolEffect(.bounce, options: .nonRepeating)
                Text("Megérkeztél").foregroundStyle(.secondary)
                Text(stop.name).font(.title.weight(.bold)).multilineTextAlignment(.center)
                Text(summary(at)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.vertical, 24)
            if !state.ridden.isEmpty { RiddenCard(rides: state.ridden) }
        }
    }

    private func summary(_ at: Date) -> String {
        guard let first = state.ridden.first?.departure else { return Budapest.clock(at) }
        return "\(Budapest.clock(at)) · az út \(Wording.duration(seconds: Int(at.timeIntervalSince(first)))) volt"
    }
}

/// A title, a sentence and what to do about it.
struct NoteCard<Actions: View>: View {
    let title: String
    let text: String
    let symbol: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack { actions }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { actions }
            }
        }
        .card()
    }
}

private struct OffRoutineCard: View {
    @Environment(AppModel.self) private var app
    let vehicle: TrackedVehicle

    var body: some View {
        let alert = TrackingAlert.offRoutine(route: vehicle.routeShortName, headsign: vehicle.headsign)
        NoteCard(title: alert.title, text: alert.body, symbol: "questionmark.circle.fill") {
            BusyButton("Átváltás") { await app.followOffRoutine() }.mainButton()
            Button("Nem") { app.core.routine.ignoreOffRoutineVehicle() }.sideButton()
        }
    }
}

private struct AlightCard: View {
    @Environment(AppModel.self) private var app
    let text: String
    let canStay: Bool

    var body: some View {
        NoteCard(title: "Leszálltál?", text: text, symbol: "figure.walk.departure") {
            Button("Leszálltam") { app.core.routine.confirmAlighted() }.mainButton()
            if canStay { Button("Még rajta vagyok") { app.core.routine.keepLookingAfterOvershoot() }.sideButton() }
        }
    }
}

/// What the ride panel adds while a routine is on a vehicle.
struct RoutineRidingCards: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let state: RoutineTrackingState

    var body: some View {
        if let vehicle = state.offRoutine { OffRoutineCard(vehicle: vehicle) }
        if case .riding(let ride) = state.phase {
            if ride.overshot {
                AlightCard(text: "A járat elhagyta a leszállóhelyet. Ha leszálltál, erősítsd meg.", canStay: false)
            } else if app.core.routine.mayHaveAlighted(now) {
                AlightCard(text: "A járműről most nincs élő adat. Ha leszálltál, erősítsd meg.", canStay: false)
            }
            if ride.scheduleOnly {
                NoteCard(
                    title: "Nincs élő adat", text: "A követés a menetrend és a telefon helye alapján megy.", symbol: "clock"
                ) {
                    Button("Leszálltam") { app.core.routine.confirmAlighted() }.sideButton()
                    Button("Nem szálltam fel") { app.core.routine.notBoarded() }.sideButton()
                }
            }
        }
        RoutineGoalCard(state: state)
    }
}

private struct RoutinePhaseCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.now) private var now
    let state: RoutineTrackingState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state.phase {
            case .locating:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Helyzet meghatározása").font(.headline)
                }
                // Until the rider is found, the plan already tells where to go.
                if let first = state.evaluation?.best?.steps.first {
                    title("Indulás innen", first.boardStop.name)
                    departures([first], boardable: [])
                }
                hint("Útközben is megtalálja a járatot.")
            case .approaching(let phase):
                title("Indulás innen", phase.stops.map(\.name).joined(separator: " / "))
                departures(state.nextDepartures(phase.legs.isEmpty ? nil : Set(phase.legs.map(\.id))), boardable: [])
                hint("A megállóhoz érve indul a járatok figyelése.")
            case .waiting(let phase) where phase.isEnd:
                title("Megérkeztél", phase.stop.name)
                hint("Ha a járművön maradsz, a követés megy tovább.")
            case .waiting(let phase):
                let legs = Set(phase.legs.map(\.id))
                let boardable = Set(state.manualBoardingCandidates(legs, now: now).map(\.tripId))
                let steps = state.nextDepartures(legs)
                title(phase.transfer ? "Átszállás" : "Indulás innen", phase.stop.name)
                departures(steps, boardable: boardable)
                hint(
                    steps.contains { boardable.contains($0.tripId) }
                        ? "Ha felszálltál, nyomd meg a Felszálltam gombot, különben lehet, hogy nem jön leszállásjelzés."
                        : phase.stayOn != nil ? "Felszálláskor magától átvált a követésre. Akkor is, ha a járművön maradsz."
                        : "Felszálláskor magától átvált a követésre."
                )
            case .riding:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Járat betöltése").font(.headline)
                }
            case .arrived: EmptyView()
            }
        }
        .card()
    }

    private func title(_ label: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(name).font(.title2.weight(.bold))
        }
    }

    private func hint(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(.secondary) }

    @ViewBuilder
    private func departures(_ steps: [BranchStep], boardable: Set<String>) -> some View {
        if steps.isEmpty {
            Text("Még nincs adat a következő járatokról.").font(.subheadline).foregroundStyle(.secondary)
        }
        ForEach(Array(steps.prefix(4).enumerated()), id: \.element.tripId) { index, step in
            let isLarge = textSize.isAccessibilitySize
            let badge = RouteBadge(step.routeShortName, color: step.routeColor, size: index == 0 ? .large : .regular)
            let time = LiveTime(step.departure, now: now, live: step.live, font: index == 0 ? .title2 : .headline)
            let way = VStack(alignment: .leading, spacing: 1) {
                Text(step.headsign.headsignEnd).font(index == 0 ? .body : .subheadline).lineLimit(isLarge ? nil : 2)
                Text(Budapest.clock(step.departure)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    badge
                    if !isLarge { way }
                    Spacer(minLength: 4)
                    time
                }
                if isLarge { way }
                // On a line of its own: which way the vehicle goes matters the most right before getting on.
                if boardable.contains(step.tripId) {
                    BusyButton("Felszálltam") { await app.board(step.tripId) }.sideButton()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// Where it ends and when, with the other ways that would still work.
private struct RoutineGoalCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let state: RoutineTrackingState

    var body: some View {
        if case .waiting(let phase) = state.phase, phase.isEnd { EmptyView() } else { card }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Úti cél").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if let best = state.evaluation?.best {
                EndsRow(alignment: .firstTextBaseline) {
                    Text(best.endStop.name).font(.headline)
                } trailing: {
                    Text(Budapest.clock(best.arrival)).font(.title3.weight(.semibold)).monospacedDigit()
                }
                EndsRow {
                    RouteChain(best.steps.map(\.badge))
                } trailing: {
                    Text(Wording.lead(Wording.minutes(from: now, to: best.arrival))).font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(state.evaluation?.alternatives.prefix(2) ?? []) { other in
                    EndsRow {
                        Text("vagy").font(.caption).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            RouteChain(other.steps.map(\.badge))
                            if other.endStop.name != best.endStop.name { Text(other.endStop.name).font(.caption).foregroundStyle(.secondary) }
                        }
                    } trailing: {
                        Text(Budapest.clock(other.arrival)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            } else if case .riding(let ride) = state.phase, ride.leg.next.isEmpty {
                // The last ride: it arrives when this vehicle does.
                EndsRow(alignment: .firstTextBaseline) {
                    Text(ride.leg.alightStop.name).font(.headline)
                } trailing: {
                    if let stop = app.core.ride.journey?.destinationStop {
                        Text(Budapest.clock(stop.effectiveArrival)).font(.title3.weight(.semibold)).monospacedDigit()
                    }
                }
            } else {
                Text(state.preset.endStops.map(\.name).joined(separator: " / ")).font(.headline)
                Text("Az érkezés akkor derül ki, ha megvan a következő járat.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

private struct RiddenCard: View {
    let rides: [RiddenLeg]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Eddig").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(Array(rides.enumerated()), id: \.offset) { _, ride in
                HStack(spacing: 10) {
                    RouteBadge(ride.route.shortName, color: ride.route.color, size: .small)
                    Text("\(ride.boardName) → \(ride.alightName)").font(.subheadline)
                    Spacer(minLength: 4)
                    if let arrival = ride.arrival { Text(Budapest.clock(arrival)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                }
            }
        }
        .card()
    }
}
