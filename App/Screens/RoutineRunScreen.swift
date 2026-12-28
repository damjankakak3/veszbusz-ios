import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class RoutineRunModel {
    private(set) var preset = Loadable<CommutePreset>.loading
    private(set) var evaluation: PresetEvaluation?
    private(set) var progress: PresetLoadProgress?
    private(set) var isRefreshing = false
    private(set) var error: String?
    private(set) var warning: String?
    private(set) var offsetNote: String?
    /// The offset the plan on screen was made with.
    private(set) var offset = 0

    func load(_ id: String, _ core: AppCore) async {
        do {
            guard let found = try await core.database.preset(id) else { return preset = .failed("Ez a rutin már nincs meg.") }
            preset = .ready(found)
        } catch {
            preset.fail(error)
        }
    }

    func evaluate(_ core: AppCore, offset new: Int, force: Bool) async {
        guard let preset = preset.value else { return }
        let before = evaluation?.best?.id, moved = new != offset
        isRefreshing = force || moved
        defer { isRefreshing = false }
        let isFirst = evaluation == nil
        let found = await core.planner.evaluate(
            preset, now: Date(), startOffsetMinutes: new, force: force, planMode: core.preferences.routinePlanMode,
            incomingTransfer: nil, onProgress: { step in
                if isFirst { Task { @MainActor in self.progress = step } }
            }
        )
        guard !Task.isCancelled else { return }
        if found.dataUnavailable, found.branches.isEmpty, evaluation?.branches.isEmpty == false {
            return warning = "Az élő adat most nem érhető el, ez a korábbi terv."
        }
        offset = new
        evaluation = found
        warning = found.dataUnavailable ? "Az élő adat részben hiányzik." : nil
        if moved {
            offsetNote = new > 0 && before != nil && before == found.best?.id
                ? "Ezt a járatot \(new) perc múlva indulva is el lehet érni, ezért nem változott az ajánlat." : nil
        }
    }

    func refreshPinned(_ pinned: PinnedRoutine, _ core: AppCore) async throws {
        isRefreshing = true
        defer { isRefreshing = false }
        core.pins.update(pinned, evaluation: try await core.pinnedRefresher.refresh(pinned.evaluation))
    }
}

/// Which way is the fastest right now, and the button that follows it.
struct RoutineRunScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let id: String
    @State private var model = RoutineRunModel()
    @State private var offset = 0.0
    @State private var isStarting = false
    @State private var conflict: String?

    private var pinned: PinnedRoutine? { app.core.pins.active.flatMap { $0.presetId == id ? $0 : nil } }
    private var evaluation: PresetEvaluation? { pinned?.evaluation ?? model.evaluation }
    private var mode: RoutinePlanMode { pinned?.planMode ?? app.core.preferences.routinePlanMode }
    private var isRunning: Bool { !app.isOpeningRide && app.core.routine.state?.preset.id == id }
    private var isBusy: Bool { isStarting || app.isOpeningRide }

    // Apart from the page: in one expression they are too much for Xcode 26.3.
    private var title: String { model.preset.value?.name ?? app.routines?.first { $0.id == id }?.name ?? "" }
    private var stages: [Int] {
        [model.preset.stage, evaluation == nil ? 0 : 1, pinned == nil ? 0 : 1, model.warning == nil ? 0 : 1, model.offsetNote == nil ? 0 : 1]
    }
    private var alternatives: [String] { (evaluation?.alternatives ?? []).map(\.id) }
    private var question: [Int] {
        [Int(offset), pinned == nil ? 0 : 1, model.preset.value?.hashValue ?? 0, app.core.preferences.routinePlanMode.rawValue]
    }
    private var asksToReplace: Binding<Bool> { Binding { conflict != nil } set: { if !$0 { conflict = nil } } }

    var body: some View {
        ZStack {
            if case .failed(let message) = model.preset {
                ContentUnavailableView("Nem található", systemImage: "questionmark.circle", description: Text(message))
            } else if let evaluation {
                list(evaluation)
            } else {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("Útvonalak összevetése").font(.headline)
                    Text(model.progress.map { "\($0.done)/\($0.total) · \($0.stopName)" } ?? " ").font(.subheadline).foregroundStyle(.secondary)
                }
                // The start button stands under it at the bottom of the page, not under the words.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .bottomBar { if model.preset.stage != 1 { startButton } }
        .settles(stages)
        .settles(alternatives)
        .settles([model.isRefreshing, isStarting])
        .task(id: app.sheet == nil) { if app.sheet == nil { await model.load(id, app.core) } }
        .whileVisible(question) { await poll() }
        .alert("Már fut egy követés", isPresented: asksToReplace, presenting: conflict) { _ in
            // The start itself replaces what is running, so a shared link stays alive.
            Button("Leállítás és indítás") { Task { await start() } }
            Button("Mégsem", role: .cancel) {}
        } message: { Text($0) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button(pinned == nil ? "Terv kitűzése" : "Kitűzés eltávolítása", systemImage: pinned == nil ? "pin" : "pin.fill") {
                if pinned != nil { return app.core.pins.clear() }
                guard let preset = model.preset.value, let evaluation = model.evaluation else { return }
                app.core.pins.pin(evaluation, of: preset, startOffsetMinutes: model.offset, planMode: app.core.preferences.routinePlanMode)
                app.say("Kitűzve két órára. A kezdőlapon is látszik.", symbol: "pin.fill")
            }
            .disabled(pinned == nil && model.evaluation?.best == nil)
            .sensoryFeedback(.selection, trigger: pinned == nil)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Szerkesztés", systemImage: "pencil") { model.preset.value.map { app.present(.editor(RoutineDraft($0))) } }
        }
    }

    private var startButton: some View {
        Button {
            if isRunning { return app.showsRide = true }
            if app.core.routine.isActive {
                conflict = "Egy másik rutin fut. Leállítod, és ezt indítod?"
            } else if app.core.ride.isActive {
                conflict = "Most egy jármű követése fut. Leállítod, és a rutint indítod?"
            } else {
                Task { await start() }
            }
        } label: {
            HStack {
                Image(systemName: isRunning ? "arrow.up.forward.app" : "play.fill")
                Text(isRunning ? "Vissza a futó rutinhoz" : "Indítás")
            }
            .busy(isBusy)
            .frame(maxWidth: .infinity)
        }
        .mainButton()
        .disabled(isBusy)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func start() async {
        isStarting = true
        await app.startRoutine(id)
        isStarting = false
    }

    private func poll() async {
        guard pinned == nil else { return await app.keepPinnedFresh() }
        guard model.preset.value != nil else { return }
        // Let the slider settle first.
        if Int(offset) != model.offset { try? await Task.sleep(for: .milliseconds(350)) }
        while !Task.isCancelled {
            await model.evaluate(app.core, offset: Int(offset), force: false)
            try? await Task.sleep(for: .seconds(30))
        }
    }

    private func refresh() async {
        guard let pinned else { return await model.evaluate(app.core, offset: Int(offset), force: true) }
        do { try await model.refreshPinned(pinned, app.core) } catch { app.fail(error) }
    }

    // MARK: Content

    private func list(_ evaluation: PresetEvaluation) -> some View {
        List {
            if let pinned {
                Section {
                    Label("Kitűzött útiterv \(Budapest.clock(pinned.expiresAt))-ig", systemImage: "pin.fill").font(.subheadline.weight(.medium))
                    Button { Task { await refresh() } } label: {
                        HStack {
                            Label("Kitűzött járatok frissítése", systemImage: "arrow.clockwise")
                            if model.isRefreshing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(model.isRefreshing)
                }
            }
            if !app.isOnline { OfflineRow() }
            if let warning = model.warning, pinned == nil { Label(warning, systemImage: "exclamationmark.triangle").labelStyle(.note).font(.footnote).foregroundStyle(.secondary) }
            if let best = evaluation.best {
                Section {
                    BranchHeadline(branch: best)
                    BranchSteps(branch: best)
                } header: {
                    Text(pinned != nil ? "A kitűzött terv" : mode == .earliestDeparture ? "Leghamarabb indul" : "Legjobb most").textCase(nil)
                } footer: {
                    if let note = model.offsetNote, pinned == nil { Text(note) }
                }
            } else {
                Section {
                    ContentUnavailableView(
                        "Most nincs jó járat", systemImage: "bus",
                        description: Text(evaluation.dataUnavailable ? "Az indulásokat nem sikerült lekérni. Húzd le a képernyőt a frissítéshez." : "Most egyik járattal sem lehet odaérni.")
                    )
                }
            }
            if pinned == nil { offsetSection }
            if !evaluation.alternatives.isEmpty {
                Section(titled: "További lehetőségek") {
                    ForEach(evaluation.alternatives) { branch in
                        DisclosureGroup { BranchSteps(branch: branch) } label: {
                            BranchRow(branch: branch, mainStop: evaluation.best?.endStop)
                        }
                    }
                }
            }
            if !evaluation.failures.isEmpty {
                Section(titled: "Nem jön össze") {
                    ForEach(evaluation.failures, id: \.self) { failure in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(failure.routeShortNames.joined(separator: ", ")) · \(failure.boardStop.name)").font(.subheadline)
                            Text(failure.reason.text).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mode == .earliestDeparture
                        ? "Azonnali indulás: a legelső jó járat nyer."
                        : "Ráérős indulás: később indul, de ugyanakkor ér oda.")
                    if pinned == nil {
                        Button {
                            app.core.preferences.routinePlanMode = mode == .earliestDeparture ? .latestDeparture : .earliestDeparture
                        } label: {
                            Text(mode == .earliestDeparture ? "Váltás ráérős indulásra" : "Váltás azonnali indulásra").reachable(14)
                        }
                        .font(.footnote.weight(.medium))
                    }
                    Text("Frissítve \(Wording.age(seconds: Int(now.timeIntervalSince(evaluation.evaluatedAt)))).")
                }
            }
        }
        .compactPage()
        .refreshable { await refresh() }
        .animation(.smooth, value: evaluation.best?.id)
    }

    private var offsetSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Indulás")
                    Spacer()
                    if model.isRefreshing { ProgressView().controlSize(.small) }
                    Text(offset == 0 ? "most" : "\(Int(offset)) perc múlva").fontWeight(.semibold).foregroundStyle(Color.brand).monospacedDigit()
                }
                Slider(value: $offset, in: 0...15, step: 1) { Text("Indulás késleltetése") }
                    .accessibilityValue(offset == 0 ? "most" : "\(Int(offset)) perc múlva")
                    .sensoryFeedback(.selection, trigger: offset)
            }
        }
    }
}

extension PresetFailureReason {
    var text: String {
        switch self {
        case .noDepartureInWindow: "Mire ez a megálló jön, már nem indul innen járat."
        case .routeNotServingAlight: "A most induló járatok nem érintik a leszállási megállót."
        case .tripDataUnavailable: "A járat adatai most nem érhetők el."
        }
    }
}

private struct BranchHeadline: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.now) private var now
    let branch: BranchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let live = branch.steps[0].live
            EndsRow(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    LiveMark(live: live)
                    Text(Wording.departure(branch.departure, now: now, live: live, short: true))
                        .font(.system(.largeTitle, weight: .bold)).monospacedDigit().foregroundStyle(live ? Color.brand : .primary)
                        .contentTransition(.numericText())
                }
                Text("múlva indul").foregroundStyle(.secondary).opacity(Wording.minutes(from: now, to: branch.departure) > 0 ? 1 : 0)
            } trailing: {
                VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 1) {
                    Text(Budapest.clock(branch.arrival)).font(.title2.weight(.semibold)).monospacedDigit()
                    Text("érkezés").font(.caption).foregroundStyle(.secondary)
                }
            }
            // A single ride says both itself, right below.
            if branch.steps.count > 1 {
                EndsRow {
                    RouteChain(branch.steps.map(\.badge))
                } trailing: {
                    Text(facts).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var facts: String {
        let wait = branch.totalWaitSeconds
        return [Wording.duration(seconds: branch.totalSeconds), wait >= 60 ? "ebből \(Wording.duration(seconds: wait)) várakozás" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

private struct BranchRow: View {
    @Environment(\.now) private var now
    let branch: BranchResult
    /// Where the best way ends: only another stop is worth a word.
    let mainStop: PresetStopRef?

    var body: some View {
        EndsRow(spacing: 10, gap: 4) {
            VStack(alignment: .leading, spacing: 4) {
                RouteChain(branch.steps.map(\.badge))
                Text(Wording.departure(branch.departure, now: now, live: branch.steps[0].live)).font(.caption).foregroundStyle(.secondary)
                if let mainStop, branch.endStop.stopId != mainStop.stopId, branch.endStop.name != mainStop.name {
                    Text("Érkezés ide: \(branch.endStop.name)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if branch.hasMissedConnection {
                    Text("A csatlakozást már nem lehet elérni").font(.caption.weight(.medium)).foregroundStyle(ArrivalStatus.delayed.color)
                } else if branch.hasTightTransfer {
                    Text("Szoros átszállás").font(.caption.weight(.medium)).foregroundStyle(ArrivalStatus.slightDelay.color)
                }
            }
        } trailing: {
            Text("\(Budapest.clock(branch.departure)) → \(Budapest.clock(branch.arrival))").font(.subheadline.weight(.medium)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Ride by ride: where to get on, where to get off, how long the wait is.
private struct BranchSteps: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let branch: BranchResult

    var body: some View {
        ForEach(Array(branch.steps.enumerated()), id: \.offset) { index, step in
            VStack(alignment: .leading, spacing: 8) {
                if index > 0 {
                    Label(transfer(step, from: branch.steps[index - 1].alightStop), systemImage: step.missedConnection ? "xmark.circle.fill" : step.tight ? "figure.run" : "figure.walk")
                        .labelStyle(.note)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(step.missedConnection ? ArrivalStatus.delayed.color : step.tight ? ArrivalStatus.slightDelay.color : .secondary)
                }
                HStack(alignment: .top, spacing: 12) {
                    RouteBadge(step.badge)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            LiveMark(live: step.live)
                            Text(step.headsign.headsignEnd).font(.subheadline.weight(.medium)).lineLimit(textSize.isAccessibilitySize ? nil : 1)
                        }
                        stop(step.departure, step.boardStop.name)
                        stop(step.arrival, step.alightStop.name)
                        Text("\(step.stopCount) megálló, \(Wording.duration(seconds: step.rideSeconds))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if step.tight, !step.missedConnection, let fallback = branch.fallbackArrival {
                    Text("A következő járattal kb. \(Budapest.clock(fallback)) az érkezés.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden, edges: index == 0 ? [] : .top)
            .accessibilityElement(children: .combine)
        }
    }

    private func stop(_ time: Date, _ name: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Budapest.clock(time)).font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(name).font(.subheadline)
        }
    }

    private func transfer(_ step: BranchStep, from stop: PresetStopRef) -> String {
        if step.missedConnection { return "Ezt a csatlakozást már nem lehet elérni" }
        let wait = Wording.duration(seconds: step.waitSecondsBefore)
        // The plan does not count walking, so the rider has to know about it.
        let meters = stop.hasCoordinates && step.boardStop.hasCoordinates
            ? distanceMeters(stop.lat, stop.lon, step.boardStop.lat, step.boardStop.lon) : 0
        if meters >= 80 { return "\(step.tight ? "Szoros átszállás" : "Átszállás"): \(wait), közben kb. \(formatMeters(meters)) séta" }
        return step.tight ? "Szoros átszállás: \(wait)" : "Átszállás, \(wait) várakozás"
    }
}
