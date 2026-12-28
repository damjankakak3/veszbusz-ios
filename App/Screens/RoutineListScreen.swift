import SwiftUI
import VeszBuszCore
import VeszBuszShared

@MainActor @Observable
final class RoutineListModel {
    struct Next {
        /// By the first leg of the ways that start with it.
        var departures: [String: StopArrival] = [:]
        var failed = false
        /// From before the last refresh, which failed.
        var isOld = false
    }

    private(set) var next: [String: Next] = [:]
    /// Only filled while the list shows the best ways.
    private(set) var plans: [String: PresetEvaluation] = [:]

    func refresh(_ presets: [CommutePreset], _ core: AppCore) async {
        while !Task.isCancelled {
            await load(presets, core, force: false)
            // A plan asks for every stop of the routine, not only the first.
            try? await Task.sleep(for: .seconds(core.preferences.routineListStyle == .bestWay ? 60 : 30))
        }
    }

    func load(_ presets: [CommutePreset], _ core: AppCore, force: Bool) async {
        switch core.preferences.routineListStyle {
        case .allWays: await loadNext(presets, core, force: force)
        case .bestWay: await loadPlans(presets, core, force: force)
        }
    }

    /// One after the other: each is a handful of requests by itself.
    private func loadPlans(_ presets: [CommutePreset], _ core: AppCore, force: Bool) async {
        for preset in presets {
            let found = await core.planner.evaluate(preset, now: Date(), force: force, planMode: core.preferences.routinePlanMode)
            guard !Task.isCancelled else { return }
            // Without data the last plan is still worth something until it leaves.
            if found.dataUnavailable, found.branches.isEmpty, let old = plans[preset.id]?.best, old.departure > Date() { continue }
            plans[preset.id] = found
        }
    }

    /// The first vehicles within the hour that start each routine.
    private func loadNext(_ presets: [CommutePreset], _ core: AppCore, force: Bool) async {
        let byStop = Dictionary(grouping: presets, by: \.startStop.stopId)
        await withTaskGroup(of: (String, [StopArrival]?).self) { group in
            var rest = byStop.keys.makeIterator()
            func addNext() {
                guard let id = rest.next(), let stop = byStop[id]?.first?.startStop else { return }
                group.addTask { (id, try? await core.routineDepartures(at: stop, force: force)) }
            }
            addNext()
            addNext()
            for await (id, arrivals) in group {
                addNext()
                let now = Date()
                for preset in byStop[id] ?? [] {
                    guard let arrivals else {
                        let old = next[preset.id]?.departures.filter { $0.value.effectiveArrival > now } ?? [:]
                        next[preset.id] = Next(departures: old, failed: old.isEmpty, isOld: !old.isEmpty)
                        continue
                    }
                    let first = await core.firstDepartures(for: preset, among: arrivals, now: now)
                    guard !Task.isCancelled else { return }
                    next[preset.id] = Next(departures: first)
                }
            }
        }
    }
}

struct RoutineListScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model = RoutineListModel()
    @State private var deleted: CommutePreset?
    /// The one that was just told to start.
    @State private var starting: String?

    private struct Question: Hashable {
        var presets: [CommutePreset]?
        var style: RoutineListStyle
    }

    var body: some View {
        ZStack {
            if let presets = app.routines {
                if presets.isEmpty, deleted == nil { empty } else { list(presets) }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .navigationTitle("Rutinok")
        .toolbar {
            if app.routines?.isEmpty == false {
                ToolbarItem(placement: .primaryAction) {
                    Button("Új rutin", systemImage: "plus") { app.present(.editor(RoutineDraft())) }
                }
            }
        }
        .settles([app.routines?.isEmpty == false ? 1 : 0, model.next.count, model.plans.count])
        .whileVisible(Question(presets: app.routines, style: app.core.preferences.routineListStyle)) { await model.refresh(app.routines ?? [], app.core) }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Még nincs rutin", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
        } description: {
            Text("Vedd fel a szokásos útvonalat, és egy koppintás megmutatja a leggyorsabb járatot.")
        } actions: {
            Button("Új rutin") { app.present(.editor(RoutineDraft())) }.mainButton()
        }
    }

    private func list(_ presets: [CommutePreset]) -> some View {
        List {
            if !app.isOnline { OfflineRow() } else if model.next.values.contains(where: \.isOld) { StaleRow() }
            if let pinned = app.core.pins.active { PinnedRoutineSection(pinned: pinned) }
            if let deleted {
                Section {
                    HStack {
                        Text("„\(deleted.name)” törölve").foregroundStyle(.secondary)
                        Spacer()
                        Button("Visszavonás") {
                            Task { if await app.edit({ try await $0.save(deleted) }) { withAnimation { self.deleted = nil } } }
                        }
                    }
                    .font(.subheadline)
                }
                .task(id: deleted.id) {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { withAnimation { self.deleted = nil } }
                }
            }
            Section {
                ForEach(presets) { preset in
                    NavigationLink(value: Screen.routine(id: preset.id)) {
                        RoutineRow(preset: preset, next: model.next[preset.id], plan: model.plans[preset.id]) {
                            if app.core.routine.state?.preset.id != preset.id { startButton(preset) }
                        }
                    }
                    // The ways need its room, and the button above them says enough.
                    .navigationLinkIndicatorVisibility(.hidden)
                    .swipeActions(edge: .trailing) {
                        Button("Törlés", systemImage: "trash", role: .destructive) { delete(preset) }.tint(.red)
                        edit(preset)
                    }
                    .swipeActions(edge: .leading) {
                        Button("Indítás", systemImage: "play.fill") { start(preset) }.tint(Color.brandFill)
                    }
                    .contextMenu {
                        Button("Indítás", systemImage: "play.fill") { start(preset) }
                        edit(preset)
                        Button("Törlés", systemImage: "trash", role: .destructive) { delete(preset) }.tint(.red)
                    }
                }
                .onMove { from, to in
                    var ids = presets.map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    Task { await app.edit { [ids] in try await $0.reorderPresets(ids) } }
                }
            }
        }
        // A card for each.
        .listRowSpacing(12)
        .refreshable { await model.load(app.routines ?? [], app.core, force: true) }
    }

    private func startButton(_ preset: CommutePreset) -> some View {
        Button { start(preset) } label: {
            ZStack {
                if starting == preset.id { ProgressView() } else { Image(systemName: "play.fill").font(.system(size: 14, weight: .semibold)) }
            }
            .foregroundStyle(Color.brand)
            .frame(width: 36, height: 36)
            .background(Color.brand.opacity(0.15), in: .circle)
            // Easier to hit than it looks, without moving the text next to it.
            .contentShape(.circle.inset(by: -6))
        }
        // Of its own: a plain one would be pressed along with the row.
        .buttonStyle(.borderless)
        .accessibilityLabel("\(preset.name) indítása")
    }

    private func edit(_ preset: CommutePreset) -> some View {
        Button("Szerkesztés", systemImage: "pencil") { app.present(.editor(RoutineDraft(preset))) }
    }

    private func start(_ preset: CommutePreset) {
        if app.core.routine.state?.preset.id == preset.id { return app.showsRide = true }
        // Its page asks before it replaces what is running.
        if app.isRiding { return app.push(.routine(id: preset.id)) }
        guard starting == nil else { return }
        starting = preset.id
        Task {
            await app.startRoutine(preset.id)
            starting = nil
        }
    }

    private func delete(_ preset: CommutePreset) {
        // Set first, so the empty page does not flash up after the last one.
        withAnimation { deleted = preset }
        Task {
            guard await app.edit({ try await $0.deletePreset(preset.id) }) else { return withAnimation { deleted = nil } }
            if app.core.pins.active?.presetId == preset.id { app.core.pins.clear() }
        }
    }
}

/// A routine with everything it can be: a line for each way, and beside it when that one leaves.
private struct RoutineRow<Start: View>: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth = 66.0
    let preset: CommutePreset
    let next: RoutineListModel.Next?
    /// The plan of now, when only the best way is asked for.
    let plan: PresetEvaluation?
    @ViewBuilder let start: Start

    /// More would push the other routines off the screen. The rest is on its page.
    private static var mostWays: Int { 4 }

    /// Counting a single one takes as much room as showing it.
    private var shown: Int { rows.count == Self.mostWays + 1 ? rows.count : Self.mostWays }

    private var showsBest: Bool { app.core.preferences.routineListStyle == .bestWay }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(preset.name).font(.headline)
                        if app.core.routine.state?.preset.id == preset.id {
                            Text("fut").font(.caption.weight(.semibold)).foregroundStyle(Color.brand)
                        }
                    }
                    Text(ends).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // All of the row in one, except the button: joined to it, opening the row would start the routine.
                .accessibilityElement(children: .combine)
                .accessibilityValue(spoken)
                start
            }
            VStack(alignment: .leading, spacing: sharesEnd ? 7 : 10) {
                ForEach(rows.prefix(shown), id: \.self, content: line)
                if rows.count > shown {
                    Text("+\(rows.count - shown) útvonal").font(.caption).foregroundStyle(.secondary)
                }
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }

    private var sharesEnd: Bool { showsBest || preset.commonDestination != nil }

    private var ends: String {
        let destination = showsBest ? plan?.best?.endStop.name ?? preset.commonDestination : preset.commonDestination
        return [preset.startStop.name, destination].compactMap { $0 }.joined(separator: " → ")
    }

    // MARK: The ways

    private struct Row: Hashable {
        var way: RoutineWay
        var departure: Date?
        var live = false
        var arrival: Date?
    }

    private var rows: [Row] {
        if showsBest {
            guard let best = plan?.best else { return [] }
            return [Row(way: RoutineWay(rides: best.rides, destination: best.endStop.name), departure: best.departure, live: best.steps[0].live, arrival: best.arrival)]
        }
        return preset.ways.map { way in
            // One that has left since says nothing about the next.
            let first = way.firstLegs.compactMap { next?.departures[$0] }.catchable(now).min { $0.effectiveArrival < $1.effectiveArrival }
            return Row(way: way, departure: first?.effectiveArrival, live: first?.hasPrediction == true)
        }
    }

    private func line(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !sharesEnd { Text(row.way.destination).font(.footnote) }
            if textSize.isAccessibilitySize {
                WayStrip(rides: row.way.rides)
                time(row)
            } else {
                HStack(spacing: 8) {
                    WayStrip(rides: row.way.rides).frame(maxWidth: .infinity, alignment: .leading)
                    // Its place is kept while nothing is known, or the line would jump.
                    ZStack { time(row) }.lineLimit(1).minimumScaleFactor(0.8).frame(width: timeWidth, alignment: .trailing)
                }
            }
            if let departure = row.departure, let arrival = row.arrival {
                Text("\(Budapest.clock(departure)) → \(Budapest.clock(arrival))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func time(_ row: Row) -> some View {
        if let departure = row.departure {
            LiveTime(departure, now: now, live: row.live, font: .subheadline.weight(.semibold), showsDay: false)
        } else if next?.departures.isEmpty == false {
            // Only this way has nothing within the hour.
            Text("később").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var note: String? {
        if showsBest {
            guard let plan else { return "Útvonalak összevetése" }
            return plan.best != nil ? nil : plan.dataUnavailable ? "Az indulások most nem érhetők el" : "Most nincs jó járat"
        }
        guard let next, next.departures.isEmpty else { return nil }
        return next.failed ? "Az indulások most nem érhetők el" : "Egy órán belül nincs indulás"
    }

    private var spoken: String {
        let lines = rows.map { row in
            [
                row.way.spoken, sharesEnd ? nil : row.way.destination,
                row.departure.map { Wording.departure($0, now: now, live: row.live) }, row.arrival.map { "érkezés \(Budapest.clock($0))" },
            ]
            .compactMap { $0 }.joined(separator: ", ")
        }
        return (lines + [note].compactMap { $0 }).joined(separator: "; ")
    }
}

/// The pinned plan, on the home screen and over the routines.
struct PinnedRoutineSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now
    let pinned: PinnedRoutine

    var body: some View {
        Section {
            NavigationLink(value: Screen.routine(id: pinned.presetId)) {
                VStack(alignment: .leading, spacing: 6) {
                    EndsRow {
                        Text(pinned.presetName).font(.headline)
                    } trailing: {
                        if let best = pinned.evaluation.best {
                            // Kept from the last look at the plan, so what was live then may be long over.
                            let live = best.steps.first?.live == true && now.timeIntervalSince(pinned.evaluation.evaluatedAt) < 180
                            HStack(spacing: 5) {
                                LiveMark(live: live)
                                Text(Wording.departure(best.departure, now: now, live: live)).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(best.departure < now ? Color(.secondaryLabel) : live ? .brand : .primary)
                            }
                        }
                    }
                    if let best = pinned.evaluation.best {
                        EndsRow {
                            RouteChain(best.steps.map(\.badge))
                        } trailing: {
                            Text("\(Budapest.clock(best.departure)) → \(Budapest.clock(best.arrival))").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                .whileVisible(pinned.pinnedAt) { await app.keepPinnedFresh() }
            }
            .swipeActions {
                Button("Kitűzés eltávolítása", systemImage: "pin.slash", role: .destructive) { app.core.pins.clear() }.tint(.red)
            }
        } header: {
            Label("Kitűzött útiterv \(Budapest.clock(pinned.expiresAt))-ig", systemImage: "pin.fill").textCase(nil)
        }
    }
}
