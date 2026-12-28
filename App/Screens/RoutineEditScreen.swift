import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// Where a ride being edited belongs in the routine.
enum RideTarget: Hashable {
    case append(WayDraft.ID)
    case edit(WayDraft.ID, RideDraft)
    case insert(before: RideDraft, WayDraft.ID)
    case newWay(after: [RideDraft])
}

struct RoutineEditScreen: View {
    private enum Step: Hashable { case start, ride(RideTarget) }
    private static let names = ["Munkába", "Haza", "Iskolába", "Edzésre", "Egyetemre"]

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let original: RoutineDraft
    @State private var draft: RoutineDraft
    @State private var path: [Step] = []
    @State private var choices: RoutineChoices?
    @State private var asksToDiscard = false
    @State private var showsProblem = false
    @State private var isSaving = false
    /// The routine before the last ride or way was deleted, until something else changes.
    @State private var beforeDelete: RoutineDraft?

    init(draft: RoutineDraft) {
        original = draft
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                name
                Section(titled: "Indulás") {
                    NavigationLink(value: Step.start) {
                        Label {
                            Text(draft.start?.name ?? "Válassz megállót").foregroundStyle(draft.start == nil ? .secondary : .primary)
                        } icon: {
                            SymbolTile(symbol: "mappin")
                        }
                    }
                }
                if let start = draft.start {
                    ForEach(Array(draft.ways.enumerated()), id: \.element.id) { index, way in section(way, index) }
                    if let beforeDelete {
                        Section {
                            Button("Törlés visszavonása", systemImage: "arrow.uturn.backward") {
                                withAnimation {
                                    let name = draft.name
                                    draft = beforeDelete
                                    draft.name = name
                                    self.beforeDelete = nil
                                }
                            }
                        }
                    }
                    addSection(start)
                }
                if showsProblem, let problem = draft.problem {
                    Label(problem, systemImage: "exclamationmark.circle.fill").font(.subheadline).foregroundStyle(ArrivalStatus.delayed.color)
                }
            }
            .compactPage()
            .settles([draft.name.isEmpty, draft.start == nil, draft.ways.isEmpty, draft.problem == nil])
            .navigationTitle(draft.id == nil ? "Új rutin" : "Rutin szerkesztése")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Mégsem") { if draft == original { dismiss() } else { asksToDiscard = true } }
                        .confirmationDialog("Elveted a módosításokat?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                            Button("Elvetés", role: .destructive) { dismiss() }
                        }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Mentés", action: save).disabled(isSaving) }
            }
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .start:
                    StopPicker(title: "Indulás") { stop in
                        beforeDelete = nil
                        draft.setStart(stop)
                        path = []
                        verify()
                    }
                case .ride(let target):
                    if let choices, let start = draft.start {
                        RideEditor(target: target, start: start, choices: choices, previous: previousAlight(target)) { apply($0, target) }
                    }
                }
            }
        }
        .interactiveDismissDisabled(draft != original)
        .onChange(of: draft != original, initial: true) { _, changed in app.hasUnsavedRoutine = changed }
        .onDisappear { app.hasUnsavedRoutine = false }
        .onAppear { if choices == nil { choices = app.core.routineChoices() } }
    }

    private var name: some View {
        Section(titled: "A rutin neve") {
            TextField("Például Munkába", text: $draft.name).submitLabel(.done)
            if draft.name.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Self.names, id: \.self) { name in
                            Button(name) { draft.name = name }.buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline)
                        }
                    }
                }
                .contentMargins(.top, 0, for: .scrollContent)
                .scrollIndicators(.hidden)
            }
        }
    }

    private func section(_ way: WayDraft, _ index: Int) -> some View {
        Section {
            ForEach(way.rides) { ride in
                NavigationLink(value: Step.ride(.edit(way.id, ride))) { RideRow(ride: ride) }
                    .swipeActions {
                        Button("Törlés", systemImage: "trash", role: .destructive) { delete { $0.removeRide(ride.id, from: way.id) } }.tint(.red)
                    }
                    .contextMenu {
                        Button("Járat beszúrása elé", systemImage: "plus") { path = [.ride(.insert(before: ride, way.id))] }
                        Button("Törlés", systemImage: "trash", role: .destructive) { delete { $0.removeRide(ride.id, from: way.id) } }.tint(.red)
                    }
            }
            if way.rides.last?.isComplete == true {
                NavigationLink(value: Step.ride(.append(way.id))) { Label("Átszállás hozzáadása", systemImage: "arrow.triangle.swap") }
                    .foregroundStyle(Color.brand)
            }
        } header: {
            HStack {
                Text(draft.ways.count == 1 ? "Útvonal" : "\(index + 1). út")
                Spacer()
                Menu {
                    Button("Másolat készítése", systemImage: "plus.square.on.square") {
                        beforeDelete = nil
                        withAnimation { draft.duplicateWay(way.id) }
                    }
                    Button("Útvonal törlése", systemImage: "trash", role: .destructive) { delete { $0.removeWay(way.id) } }.tint(.red)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.body).frame(width: 44, height: 28).contentShape(.rect)
                }
                .accessibilityLabel("Az útvonal műveletei")
            }
            .textCase(nil)
        } footer: {
            if let issue = draft.issue(of: way) { Text(issue).foregroundStyle(ArrivalStatus.delayed.color) }
        }
    }

    @ViewBuilder
    private func addSection(_ start: PresetStopRef) -> some View {
        let forks = draft.forkPoints
        Section {
            if draft.ways.isEmpty {
                NavigationLink(value: Step.ride(.newWay(after: []))) { Label("Első járat hozzáadása", systemImage: "plus") }
                    .foregroundStyle(Color.brand)
            } else if forks.count < 2 {
                NavigationLink(value: Step.ride(.newWay(after: []))) { Label("Másik útvonal hozzáadása", systemImage: "arrow.triangle.branch") }
                    .foregroundStyle(Color.brand)
            } else {
                Menu {
                    Section(titled: "Honnan tér el az új útvonal?") {
                        ForEach(forks, id: \.self) { fork in
                            Button(fork.prefix.isEmpty ? "Rögtön az indulásnál" : "Átszállás után: \(fork.stop.name)") {
                                path = [.ride(.newWay(after: fork.prefix))]
                            }
                        }
                    }
                } label: {
                    Label("Másik útvonal hozzáadása", systemImage: "arrow.triangle.branch")
                }
            }
        } footer: {
            Text(draft.ways.isEmpty
                ? "Add meg a járatot és a leszállóhelyet."
                : "Ha van más útvonal is, vedd fel azt is. Indításkor a leggyorsabb az ajánlott.")
        }
    }

    private func previousAlight(_ target: RideTarget) -> PresetStopRef? {
        switch target {
        case .append(let way): return draft.ways.first { $0.id == way }?.rides.last?.alight
        case .newWay(let prefix): return prefix.last?.alight
        case .edit(let way, let ride), .insert(let ride, let way):
            guard let rides = draft.ways.first(where: { $0.id == way })?.rides, let at = rides.firstIndex(where: { $0.id == ride.id }), at > 0 else { return nil }
            return rides[at - 1].alight
        }
    }

    private func delete(_ change: (inout RoutineDraft) -> Void) {
        beforeDelete = draft
        withAnimation { change(&draft) }
    }

    private func apply(_ ride: RideDraft, _ target: RideTarget) {
        beforeDelete = nil
        withAnimation {
            switch target {
            case .append(let way): draft.append(ride, to: way)
            case .edit(let way, _): draft.replace(ride, in: way)
            case .insert(let following, let way): draft.insert(ride, before: following.id, in: way)
            case .newWay(let prefix): draft.addWay(after: prefix, ride)
            }
        }
        path = []
        verify()
    }

    /// Rides whose board stop changed under them: does the line still call at the old alight?
    private func verify() {
        guard let choices else { return }
        for ride in draft.ways.flatMap(\.rides) where ride.alightNeedsCheck {
            Task {
                let options = await choices.alights(from: ride.board, on: ride.routes).flatMap(\.options)
                if options.contains(where: { $0.stop.stopId == ride.alight?.stopId }) { draft.markChecked(ride) }
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard let preset = draft.preset else { return withAnimation { showsProblem = true } }
        isSaving = true
        Task {
            defer { isSaving = false }
            guard await app.edit({ try await $0.save(preset) }) else { return }
            // A plan pinned earlier goes the old way.
            if app.core.pins.active?.presetId == preset.id, preset.legs != original.preset?.legs { app.core.pins.clear() }
            app.say(original.id == nil ? "Rutin mentve." : "Módosítások mentve.")
            dismiss()
        }
    }
}

private struct RideRow: View {
    let ride: RideDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BadgeFlow { ForEach(ride.routes.displayOrdered, id: \.key) { RouteBadge($0.shortName, color: $0.color, size: .small) } }
            Text("\(ride.board.name) → \(ride.alight?.name ?? "?")").font(.subheadline)
            if ride.alightNeedsCheck {
                Label("Ellenőrizd: lehet, hogy a járat nem áll meg itt.", systemImage: "exclamationmark.triangle.fill").labelStyle(.note)
                    .font(.caption).foregroundStyle(ArrivalStatus.slightDelay.color)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One ride on one page: where from, with what, where to.
private struct RideEditor: View {
    @Environment(AppModel.self) private var app
    let target: RideTarget
    let choices: RoutineChoices
    let previous: PresetStopRef?
    let done: (RideDraft) -> Void

    @State private var ride: RideDraft
    @State private var lines: [PresetRouteRef]?
    @State private var alights: [AlightSection]?
    /// The stop and lines `alights` was loaded for.
    @State private var alightsKey: [String]?
    @State private var picks: Pick?
    private let openedKey: [String]
    private let opened: RideDraft
    @State private var isFinished = false

    private enum Pick: Identifiable { case board, alight; var id: Self { self } }

    init(target: RideTarget, start: PresetStopRef, choices: RoutineChoices, previous: PresetStopRef?, done: @escaping (RideDraft) -> Void) {
        self.target = target
        self.choices = choices
        self.previous = previous
        self.done = done
        let ride = switch target {
        case .edit(_, let ride): ride
        case .insert(let following, _): RideDraft(board: following.board, routes: [], alight: nil)
        case .append, .newWay: RideDraft(board: previous ?? start, routes: [], alight: nil)
        }
        _ride = State(initialValue: ride)
        openedKey = Self.key(ride)
        opened = ride
    }

    private static func key(_ ride: RideDraft) -> [String] { [ride.board.stopId] + ride.routes.map(\.key).sorted() }

    // Apart from the page: in one expression they are too much for Xcode 26.3.
    private var offered: [String] {
        let keys: [String] = (lines ?? []).map(\.key), stops: [String] = (alights ?? []).flatMap(\.options).map(\.stop.stopId)
        return keys + stops
    }
    private var subtitle: String { ride.routes.isEmpty ? " " : ride.routes.displayOrdered.map(\.shortName).joined(separator: ", ") }

    var body: some View {
        Form {
            Section(titled: "Válassz felszállóhelyet") {
                if previous == nil {
                    Label { Text(ride.board.name) } icon: { SymbolTile(symbol: "mappin") }
                } else {
                    Button { picks = .board } label: {
                        HStack {
                            Label { Text(ride.board.name).foregroundStyle(Color.primary) } icon: { SymbolTile(symbol: "mappin") }
                            Spacer()
                            Text("Módosítás").font(.subheadline)
                        }
                    }
                }
            }
            Section {
                if let lines {
                    if lines.isEmpty { Text(app.isOnline ? "Ehhez a megállóhoz most nincs járat. Lehet, hogy a túloldali megálló kell." : "Nincs internet, ezért a járatok nem töltődnek be.").foregroundStyle(.secondary) }
                    BadgeFlow(spacing: 8) { ForEach(lines, id: \.key) { line in toggle(line) } }.padding(.vertical, 4)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } header: {
                Text("Válassz járatot").textCase(nil)
            } footer: {
                Text("Ha több is jó, jelöld be mindet: indításkor az nyer, amelyik hamarabb jön.")
            }
            if !ride.routes.isEmpty { alightSections }
        }
        .compactPage()
        .settles([lines == nil, ride.routes.isEmpty, alights == nil, ride.alight == nil])
        .settles(offered)
        .titles(title, subtitle, isCentered: true)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Kész", action: finish).disabled(!ride.isComplete) }
        }
        // The back button keeps what is ready, like everywhere in iOS.
        .onDisappear { if !isFinished, ride != opened, ride.isComplete { finish() } }
        .task(id: [ride.board.stopId, "\(app.reconnections)"]) { await loadLines() }
        .task(id: Self.key(ride) + ["\(app.reconnections)"]) { await loadAlights() }
        .sheet(item: $picks) { pick in
            NavigationStack {
                StopPicker(title: pick == .board ? "Válassz felszállóhelyet" : "Válassz leszállóhelyet", previous: pick == .board ? previous : nil, near: previous) { stop in
                    if pick == .alight {
                        ride.alight = stop
                        ride.alightNeedsCheck = false
                    } else if stop.stopId != ride.board.stopId {
                        ride = RideDraft(id: ride.id, board: stop, routes: [], alight: nil)
                    }
                    picks = nil
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Mégsem") { picks = nil } } }
            }
        }
    }

    private func loadLines() async {
        lines = nil
        ride.board = await choices.locate(ride.board)
        let found = await choices.routes(at: ride.board)
        guard !Task.isCancelled else { return }
        // Lines chosen earlier stay on offer even when nothing leaves now.
        lines = (found + ride.routes.filter { chosen in !found.contains { $0.key == chosen.key } }).displayOrdered
    }

    private func loadAlights() async {
        let key = Self.key(ride)
        guard !ride.routes.isEmpty else { return alights = nil }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let found = await choices.alights(from: ride.board, on: ride.routes)
        guard !Task.isCancelled else { return }
        alights = found
        alightsKey = key
    }

    private func finish() {
        isFinished = true
        // Another line, or a stop found by name, may not go together.
        let key = Self.key(ride)
        let options = alightsKey == key ? (alights ?? []).flatMap(\.options) : []
        if !options.isEmpty {
            ride.alightNeedsCheck = !options.contains { $0.stop.stopId == ride.alight?.stopId }
        } else if key != openedKey {
            // Done before the list came: the routine's page looks it up.
            ride.alightNeedsCheck = true
        }
        done(ride)
    }

    private var title: String {
        switch target {
        case .append: "Átszállás"
        case .edit: "Járat módosítása"
        case .insert: "Járat beszúrása"
        case .newWay(let prefix): prefix.isEmpty ? "Új járat" : "Új leágazás"
        }
    }

    private func toggle(_ line: PresetRouteRef) -> some View {
        let isOn = ride.routes.contains { $0.key == line.key }
        return Button {
            if isOn { ride.routes.removeAll { $0.key == line.key } } else { ride.routes.append(line) }
        } label: {
            // Marked like selected photos, so it reads as "any number of these".
            RouteBadge(line.shortName, color: line.color, size: .large)
                .padding(4)
                .overlay { if isOn { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.brand, lineWidth: 2.5) } }
                .overlay(alignment: .topTrailing) {
                    if isOn {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white, Color.brand)
                            .offset(x: 6, y: -6)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel("\(line.shortName) járat")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private var alightSections: some View {
        if let alights {
            let listed = alights.flatMap(\.options).contains { $0.stop.stopId == ride.alight?.stopId }
            if let alight = ride.alight, !listed {
                Section(titled: "Itt szállsz le") {
                    Label(alight.name, systemImage: "checkmark").foregroundStyle(Color.brand)
                    if ride.alightNeedsCheck { Text("Ellenőrizd: lehet, hogy a járat nem áll meg itt.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            ForEach(alights) { section in
                Section(titled: section.title == "Megállók" ? "Válassz leszállóhelyet" : "Leszállás \(section.title) felé") {
                    ForEach(section.options) { option in
                        Button {
                            ride.alight = option.stop
                            ride.alightNeedsCheck = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.stop.name).foregroundStyle(Color.primary)
                                    if !option.servedByAll {
                                        Text("Csak \(option.routes.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if option.stop.stopId == ride.alight?.stopId { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.brand) }
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityAddTraits(option.stop.stopId == ride.alight?.stopId ? .isSelected : [])
                    }
                }
            }
            if alights.isEmpty {
                Section(titled: "Válassz leszállóhelyet") {
                    Text("A megállók listája most nem érhető el.").foregroundStyle(.secondary)
                    Button("Keresés név szerint", systemImage: "magnifyingglass") { picks = .alight }
                }
            } else {
                Section { Button("Nincs a listában? Keresés név szerint", systemImage: "magnifyingglass") { picks = .alight } }
            }
        } else {
            Section(titled: "Válassz leszállóhelyet") { ProgressView().frame(maxWidth: .infinity) }
        }
    }
}

/// Search by name, with likely stops before anything is typed.
struct StopPicker: View {
    @Environment(AppModel.self) private var app
    let title: String
    var previous: PresetStopRef?
    var near: PresetStopRef?
    /// Nobody goes where they already are: recent stops instead of the nearest ones.
    var isDestination = false
    /// The stop, and which way its vehicles go.
    let pick: (PresetStopRef) -> Void

    @State private var text = ""
    @State private var results: [TransitStop]?
    @State private var error: String?
    @State private var favorites: [TransitStop] = []
    @State private var nearby: [TransitStop] = []
    @State private var recents: [TransitStop] = []
    @State private var hasLoaded = false

    var body: some View {
        List {
            if let results {
                ForEach(results) { row($0) }
                if let error {
                    ContentUnavailableView("Nem sikerült keresni", systemImage: "wifi.exclamationmark", description: Text(error)).listRowBackground(Color.clear)
                } else if results.isEmpty {
                    ContentUnavailableView(
                        "Nincs ilyen megálló", systemImage: "magnifyingglass",
                        description: Text("Címre nem lehet keresni. Próbáld a legközelebbi megálló nevének egy részletével.")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                if let previous {
                    Section(titled: "Az előző leszállóhely") {
                        Button { pick(previous) } label: { Label(previous.name, systemImage: "figure.walk.departure") }
                    }
                }
                if !nearby.isEmpty {
                    Section {
                        ForEach(nearby) { row($0) }
                    } header: {
                        Text(near == nil ? "A közelben" : "Gyalog elérhető").textCase(nil)
                    } footer: {
                        if near != nil { Text("A séta ideje nincs benne, hagyj rá időt.") }
                    }
                }
                if !favorites.isEmpty, near == nil { Section(titled: "Kedvencek") { ForEach(favorites) { row($0, showsWay: !isDestination) } } }
                if !recents.isEmpty { Section(titled: "Legutóbbiak") { ForEach(recents) { row($0) } } }
                if hasLoaded, previous == nil, nearby.isEmpty, favorites.isEmpty, recents.isEmpty {
                    ContentUnavailableView("Keress rá a megállóra", systemImage: "magnifyingglass", description: Text("Elég a nevének egy részlete."))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .compactPage()
        // A list without rows would be white, and turn grey with the first of them.
        .scrollContentBackground(.hidden).background(Color(.systemGroupedBackground))
        .settles([results == nil, results?.isEmpty == true, error == nil, nearby.isEmpty, favorites.isEmpty, recents.isEmpty])
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Megálló neve")
        .autocorrectionDisabled()
        .task(id: "\(text)|\(app.reconnections)") { await search() }
        .task {
            defer { hasLoaded = true }
            // Outside Budapest nothing tells which lines leave from where.
            favorites = ((try? await app.core.database.favorites()) ?? []).filter { !isScheduledV2StopId($0.id) }
            if isDestination {
                // Either side of the road will do.
                var titles = Set<String>()
                favorites = favorites.filter { titles.insert($0.title).inserted }
                let found = ((try? await app.core.database.recents()) ?? []).map(\.stop)
                recents = Array(found.filter { stop in !isScheduledV2StopId(stop.id) && !favorites.contains { $0.id == stop.id } }.prefix(5))
                return
            }
            let place = near.map { GeoPt(lat: $0.lat, lon: $0.lon) } ?? app.location.here
            if let place, place.lat != 0 {
                nearby = ((try? await app.core.stops.nearby(place, radius: 500)) ?? [])
                    .filter { $0.id != previous?.stopId && !isScheduledV2StopId($0.id) }.prefix(12).map { $0 }
            }
        }
    }

    private func row(_ stop: TransitStop, showsWay: Bool = true) -> some View {
        Button {
            if isDestination { Task { try? await app.core.database.addRecent(stop) } }
            pick(PresetStopRef(stop))
        } label: {
            StopLabel(stop: stop, showsWay: showsWay).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func search() async {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return results = nil }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let found = try await app.core.stops.search(query)
            guard !Task.isCancelled else { return }
            results = found
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            self.error = error.userMessage
        }
    }
}
