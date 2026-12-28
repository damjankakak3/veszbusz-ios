import SwiftUI
import VeszBuszCore
import VeszBuszShared

struct SettingsScreen: View {
    private enum Confirm: Identifiable {
        case signOut, forceSignOut(String), delete, othersData
        var id: String { switch self { case .signOut: "out"; case .forceSignOut: "force"; case .delete: "delete"; case .othersData: "others" } }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var icon = IconScreen.current
    @State private var isBusy = false
    @State private var confirm: Confirm?

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        @Bindable var preferences = app.core.preferences
        NavigationStack {
            Form {
                if app.core.account.isAvailable { account }
                Section {
                    NavigationLink { StatisticsScreen() } label: { row("Statisztikák", "chart.bar.fill") }
                    if app.core.account.isSignedIn {
                        NavigationLink { FriendsScreen() } label: {
                            row("Ismerősök", "person.2.fill").badge(app.core.friends.incoming.count)
                        }
                    }
                }
                Section(titled: "Megjelenés") {
                    HStack {
                        row("Téma", "circle.lefthalf.filled")
                        Spacer(minLength: 8)
                        Picker("Téma", selection: $preferences.theme) {
                            Text("Rendszer").tag(ThemeMode.system)
                            Text("Világos").tag(ThemeMode.light)
                            Text("Sötét").tag(ThemeMode.dark)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    HStack {
                        row("Rutinok listája", "list.bullet")
                        Spacer(minLength: 8)
                        Picker("Rutinok listája", selection: $preferences.routineListStyle) {
                            Text("Minden útvonal").tag(RoutineListStyle.allWays)
                            Text("Csak a legjobb").tag(RoutineListStyle.bestWay)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    NavigationLink { IconScreen() } label: {
                        Label { Text("Alkalmazásikon") } icon: { AppIconArt(icon, size: 30) }
                    }
                }
                Section {
                    Picker(selection: $preferences.routinePlanMode) {
                        Text("Ráérős indulás").tag(RoutinePlanMode.latestDeparture)
                        Text("Azonnali indulás").tag(RoutinePlanMode.earliestDeparture)
                    } label: {
                        Text("Melyik indulást ajánlja a rutin?")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Melyik indulást ajánlja a rutin?").textCase(nil)
                } footer: {
                    Text(preferences.routinePlanMode == .latestDeparture
                        ? "Később indul, nagyjából ugyanakkor ér oda, és kevesebbet kell várni a megállóban."
                        : "A legelső jó járattal indul, akkor is, ha az átszállásnál többet kell várni.")
                }
                Section {
                    NavigationLink { BugReportScreen() } label: { row("Hibajelentés", "ladybug.fill") }
                    if let privacy = URL(string: "https://vezbusz.xtn.hu/privacy") {
                        Link(destination: privacy) {
                            HStack {
                                row("Adatvédelmi tájékoztató", "hand.raised.fill")
                                Spacer()
                                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                        .foregroundStyle(Color.primary)
                    }
                    LabeledContent { Text(Self.version) } label: { row("Verzió", "info.circle.fill") }
                }
                if app.core.account.isSignedIn {
                    Section {
                        Button("Kijelentkezés", role: .destructive) { confirm = .signOut }
                        Button("Fiók törlése", role: .destructive) { confirm = .delete }
                    }
                    .disabled(isBusy)
                }
            }
            .compactPage()
            .settles([app.core.account.isSignedIn, app.core.account.needsSignIn, app.core.sync.isSyncing, isBusy])
            .navigationTitle("Beállítások")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { icon = IconScreen.current }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Kész") { dismiss() } } }
        }
        .alert(alertTitle, isPresented: Binding { confirm != nil } set: { if !$0 { confirm = nil } }, presenting: confirm) { kind in
            switch kind {
            case .signOut: Button("Kijelentkezés", role: .destructive) { Task { await signOut(force: false) } }
            case .forceSignOut: Button("Kijelentkezés így is", role: .destructive) { Task { await signOut(force: true) } }
            case .delete: Button("Törlés", role: .destructive) { Task { await deleteAccount() } }
            case .othersData:
                Button("Megtartás") { settle(keep: true) }
                Button("Törlés a telefonról", role: .destructive) { settle(keep: false) }
            }
            Button("Mégsem", role: .cancel) {}
        } message: { kind in
            switch kind {
            case .signOut: Text("Az adatok a fiókban megmaradnak, erről a telefonról eltűnnek.")
            case .forceSignOut(let reason): Text("\(reason) Ha most kijelentkezel, a fel nem töltött módosítások elvesznek.")
            case .delete: Text("Végleg törlődik a fiók és minden adat a szerverről. Ezt nem lehet visszavonni.")
            case .othersData: Text("Kedvencek, rutinok és utazások egy másik fiókból. Ha megtartod őket, ebbe a fiókba is bekerülhetnek. A döntésig szünetel a szinkronizálás.")
            }
        }
        // The sign-in's own page has to be gone first, or the question would be dropped.
        .task(id: app.core.sync.holdsOthersData) {
            guard app.core.sync.holdsOthersData, (try? await Task.sleep(for: .milliseconds(600))) != nil, confirm == nil else { return }
            confirm = .othersData
        }
        .task {
            guard app.core.account.isSignedIn else { return }
            try? await app.core.friends.refresh()
            await app.core.account.checkSession()
        }
    }

    private var alertTitle: String {
        switch confirm {
        case .delete: "Törlöd a fiókot?"
        case .forceSignOut: "Nem sikerült mindent feltölteni"
        case .othersData: "Egy másik fiók adatai vannak a telefonon"
        default: "Kijelentkezel?"
        }
    }

    private func row(_ title: String, _ symbol: String) -> some View { Label { Text(title) } icon: { SymbolTile(symbol: symbol) } }

    @ViewBuilder
    private var account: some View {
        if let user = app.core.account.user {
            Section {
                HStack(spacing: 14) {
                    Avatar(name: user.name ?? user.email ?? "?", url: user.photoURL, size: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(user.name ?? "Fiók").font(.headline)
                        if let email = user.email { Text(email).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                if app.core.account.needsSignIn {
                    Button { signIn() } label: {
                        HStack {
                            Label("Jelentkezz be újra", systemImage: "person.crop.circle.badge.exclamationmark")
                            if isBusy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(isBusy)
                }
                Button {
                    if app.core.sync.holdsOthersData { return confirm = .othersData }
                    Task { say(synced: await app.core.sync.sync(.full)) }
                } label: {
                    HStack {
                        Label("Szinkronizálás", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if app.core.sync.isSyncing {
                            ProgressView()
                        } else if let last = app.core.sync.lastSync {
                            Text(last, format: .relative(presentation: .named)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(app.core.sync.isSyncing || app.core.account.needsSignIn)
            } footer: {
                if app.core.account.needsSignIn {
                    Text("Lejárt a bejelentkezés. A telefonon minden megvan, de addig nem kerül át a többi készülékre.")
                } else if let problem = app.core.sync.lastError {
                    // It stays: a message that goes away leaves nobody the wiser when it has not worked for days.
                    Text(problem).foregroundStyle(.orange)
                }
            }
        } else {
            Section {
                Button { signIn() } label: {
                    HStack {
                        row("Bejelentkezés Google-fiókkal", "person.crop.circle.fill")
                        if isBusy { Spacer(); ProgressView() }
                    }
                }
                .foregroundStyle(Color.primary)
                .disabled(isBusy)
            } footer: {
                Text("Nem kötelező. Bejelentkezés után a kedvencek, a rutinok, a keresések és az utazások a fiókba kerülnek, és a többi telefonon is meglesznek.")
            }
        }
    }

    private func signIn() {
        Task {
            isBusy = true
            await app.signInWithGoogle()
            isBusy = false
        }
    }

    private func say(synced: Bool) {
        if synced { app.say("Minden szinkronban.") } else {
            app.say(app.core.sync.lastError ?? "Nem sikerült szinkronizálni.", symbol: "exclamationmark.triangle.fill")
        }
    }

    private func settle(keep: Bool) {
        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                say(synced: try await app.core.sync.settleOthersData(keep: keep))
                try? await app.core.friends.refresh()
            } catch {
                app.fail(error)
            }
        }
    }

    private func signOut(force: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await app.core.sync.signOut(force: force)
            app.say("Sikeres kijelentkezés.")
        } catch {
            // Offline it fails at once, while the first question is still closing, and then the second would be dropped.
            try? await Task.sleep(for: .milliseconds(600))
            confirm = .forceSignOut(error.userMessage)
        }
    }

    private func deleteAccount() async {
        isBusy = true
        defer { isBusy = false }
        do {
            if try await app.core.sync.deleteAccount() {
                app.say("A fiók törölve.")
            } else {
                app.say("Az adatok törölve. A fiók végleges törléséhez jelentkezz be újra, és töröld még egyszer.", symbol: "info.circle.fill")
            }
        } catch {
            app.fail(error)
        }
    }
}

// MARK: - Icon

private struct IconScreen: View {
    private static let icons: [(name: String?, title: String, art: AppIconArt.Variant)] = [
        (nil, "Zöld", .standard), ("Oled", "OLED", .oled), ("White", "Fehér", .white),
        ("Blue", "Kék", .blue), ("Sage", "Zsálya", .sage), ("Purple", "Lila", .purple),
    ]

    static var current: AppIconArt.Variant {
        icons.first { $0.name == UIApplication.shared.alternateIconName }?.art ?? .standard
    }

    @Environment(AppModel.self) private var app
    @State private var current = UIApplication.shared.alternateIconName

    var body: some View {
        ScrollView {
            IconGrid {
                ForEach(Self.icons, id: \.title) { icon in
                    Button { choose(icon.name) } label: {
                        VStack(spacing: 8) {
                            AppIconArt(icon.art, size: 76)
                                .padding(5)
                                .overlay {
                                    if icon.name == current { RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(Color.brand, lineWidth: 3) }
                                }
                            Text(icon.title).font(.subheadline.weight(icon.name == current ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(icon.name == current ? .isSelected : [])
                }
            }
            .padding(20)
        }
        .groupedBackground()
        .navigationTitle("Alkalmazásikon")
        .sensoryFeedback(.selection, trigger: current)
    }

    private func choose(_ name: String?) {
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                current = name
            } catch {
                app.say("Nem sikerült ikont váltani.", symbol: "exclamationmark.triangle.fill")
            }
        }
    }
}

// MARK: - Statistics

private struct StatisticsScreen: View {
    private static let days = ["H", "K", "Sze", "Cs", "P", "Szo", "V"]
    private static let onDays = ["hétfőn", "kedden", "szerdán", "csütörtökön", "pénteken", "szombaton", "vasárnap"]

    @Environment(AppModel.self) private var app
    @State private var statistics: TravelStatistics?

    var body: some View {
        Group {
            if let statistics {
                if statistics.isEmpty {
                    ContentUnavailableView("Még nincs adat", systemImage: "chart.bar", description: Text("Utazz az appal, és itt megjelennek a statisztikák."))
                } else {
                    list(statistics)
                }
            } else {
                ProgressView()
            }
        }
        .groupedBackground()
        .settles(statistics == nil)
        .navigationTitle("Statisztikák")
        .task { for await _ in app.core.database.changes(.history) { statistics = try? await app.core.database.statistics() } }
    }

    private func list(_ s: TravelStatistics) -> some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 0) {
                    count("Elmúlt 7 nap", s.week)
                    Divider()
                    count("Elmúlt 30 nap", s.month)
                    Divider()
                    count("Elmúlt egy év", s.year)
                }
            } footer: {
                Text("Összesen \(s.trips) utazás" + (s.stopsViewed > 0 ? " és \(s.stopsViewed) megnézett megálló." : "."))
            }
            if s.savedCO2Kg > 0 {
                Section {
                    HStack(spacing: 14) {
                        SymbolTile(symbol: "leaf.fill")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(s.savedCO2Kg) kg CO₂").font(.title3.weight(.semibold))
                            Text("Becsült megtakarítás egy év alatt, kb. \(s.kilometers) km autózás helyett.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let rhythm = s.rhythm { rhythmSection(rhythm) }
            if !s.topRoutes.isEmpty {
                Section(titled: "Leggyakoribb járatok") {
                    let most = s.topRoutes.map(\.count).max() ?? 1
                    ForEach(s.topRoutes, id: \.name) { route in
                        HStack(spacing: 12) {
                            RouteBadge(route.name, color: s.routeColors[route.name]).frame(minWidth: 56, alignment: .leading)
                            // Long next to the others: at a glance which one it mostly is.
                            ProgressView(value: Double(route.count), total: Double(most))
                                .tint(Color(hex: RouteColors.hex(route.name, api: s.routeColors[route.name])))
                                .accessibilityHidden(true)
                            times(route.count).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !s.topStops.isEmpty {
                Section(titled: "Leggyakoribb megállók") { ForEach(s.topStops, id: \.name) { stop in LabeledContent { times(stop.count) } label: { Text(stop.name) } } }
            }
            if !s.topVehicles.isEmpty {
                Section(titled: "Leggyakoribb járművek") {
                    ForEach(s.topVehicles, id: \.vehicleId) { vehicle in
                        LabeledContent { times(vehicle.count) } label: {
                            Text(vehicle.label ?? String(vehicle.vehicleId.split(separator: "_").last ?? ""))
                            Text("Járat: \(vehicle.routeShortNames.joined(separator: ", "))")
                        }
                    }
                }
            }
        }
        .compactPage()
    }

    private func times(_ count: Int) -> some View { Text("\(count)×").monospacedDigit() }

    private func count(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.title.weight(.bold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func rhythmSection(_ rhythm: TravelRhythm) -> some View {
        let most = Double(max(1, rhythm.weekdays.max() ?? 1))
        return Section {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(rhythm.weekdays.enumerated()), id: \.offset) { day, count in
                    VStack(spacing: 5) {
                        UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5)
                            .fill(day == rhythm.peakWeekday ? AnyShapeStyle(Color.brand) : AnyShapeStyle(.tertiary))
                            .frame(height: max(3, 84 * Double(count) / most))
                        Text(Self.days[day]).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 110, alignment: .bottom)
            .accessibilityHidden(true)
            Text("A legtöbb utazás \(Self.onDays[rhythm.peakWeekday]) van, \(rhythm.peakHour) és \(rhythm.peakHour + 1) óra között.").font(.subheadline)
        } header: {
            Text("Utazások napszak szerint").textCase(nil)
        } footer: {
            Text("Az elmúlt egy év utazásai alapján.")
        }
    }
}

// MARK: - Friends

struct FriendsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var isAdding = false
    @State private var email = ""
    @State private var removed: Friend?
    @State private var error: String?

    var body: some View {
        let friends = app.core.friends
        List {
            if !friends.isLoaded {
                if let error {
                    FailureView(title: "Nem sikerült betölteni az ismerősöket", message: error) { await load() }.listRowBackground(Color.clear)
                } else {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            } else if !friends.isAvailable {
                Text("Az ismerősökhöz Google-fiókkal kell bejelentkezni.")
            } else {
                content(friends)
            }
        }
        .compactPage()
        .settles([friends.isLoaded, friends.isAvailable, error == nil])
        .settles(friends.incoming.map(\.uid) + friends.friends.map(\.uid) + friends.outgoing)
        .navigationTitle("Ismerősök")
        .toolbar {
            if friends.isAvailable {
                ToolbarItem(placement: .primaryAction) { Button("Ismerős hozzáadása", systemImage: "person.badge.plus") { isAdding = true } }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .alert("Ismerős hozzáadása", isPresented: $isAdding) {
            TextField("E-mail-cím", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never)
            Button("Küldés") { send() }
            Button("Mégsem", role: .cancel) {}
        } message: {
            Text("Írd be a Google-fiókja e-mail-címét. Ha elfogadja, egy koppintással megy az élő követés oda és vissza.")
        }
        .confirmationDialog(
            "Törlöd az ismerősök közül?", isPresented: Binding { removed != nil } set: { if !$0 { removed = nil } }, titleVisibility: .visible, presenting: removed
        ) { friend in
            Button("Törlés", role: .destructive) { run("Törölve az ismerősök közül.") { try await friends.remove(friend) } }
        } message: { Text("\($0.name) nem kap róla értesítést. Később újra fel lehet kérni.") }
    }

    @ViewBuilder
    private func content(_ friends: Friends) -> some View {
        if !friends.incoming.isEmpty {
            Section(titled: "Felkérések") {
                ForEach(friends.incoming) { friend in
                    VStack(alignment: .leading, spacing: 10) {
                        label(friend)
                        HStack {
                            Button("Elfogadás") { run("\(friend.name) mostantól az ismerősök között van.") { try await friends.accept(friend) } }.mainButton()
                            Button("Elutasítás") { run("Felkérés elutasítva.") { try await friends.remove(friend) } }.sideButton()
                        }
                    }
                }
            }
        }
        Section {
            ForEach(friends.friends) { friend in
                label(friend).swipeActions { Button("Törlés", systemImage: "trash", role: .destructive) { removed = friend }.tint(.red) }
            }
            if friends.friends.isEmpty { Text("Még nincs ismerős. Add hozzá valakinek az e-mail-címét.").foregroundStyle(.secondary) }
        } header: {
            Text("Ismerősök").textCase(nil)
        } footer: {
            Text("Az élő követés egy koppintással elküldhető nekik. Addig semmit sem látnak belőle.")
        }
        if !friends.outgoing.isEmpty {
            Section(titled: "Elküldött felkérések") {
                ForEach(friends.outgoing, id: \.self) { email in
                    LabeledContent(email, value: "Válaszra vár")
                        .swipeActions { Button("Visszavonás", role: .destructive) { run("Felkérés visszavonva.") { try await friends.withdraw(email) } }.tint(.red) }
                }
            }
        }
    }

    private func label(_ friend: Friend) -> some View {
        HStack(spacing: 12) {
            Avatar(name: friend.name, url: friend.photoUrl, size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(friend.name)
                if let email = friend.email { Text(email).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        do {
            try await app.core.friends.refresh()
            error = nil
        } catch {
            self.error = error.userMessage
            // The list stays, as it was the last time.
            if app.core.friends.isLoaded { app.fail(error) }
        }
    }

    private func send() {
        guard let address = Friends.normalizedEmail(email) else { return app.say("Ez nem tűnik e-mail-címnek.", symbol: "exclamationmark.triangle.fill") }
        run("Felkérés elküldve.") {
            try await app.core.friends.request(address)
            email = ""
        }
    }

    private func run(_ done: String, _ work: @escaping () async throws -> Void) {
        Task { do { try await work(); app.say(done) } catch { app.fail(error) } }
    }
}

// MARK: - Bug report

private struct BugReportScreen: View {
    private enum Category: String, CaseIterable {
        case ui = "UI", crash = "CRASH", performance = "PERFORMANCE", other = "OTHER"

        var title: String {
            switch self {
            case .ui: "Rosszul jelenik meg valami"
            case .crash: "Bezárult vagy lefagyott"
            case .performance: "Lassú, akad vagy sokat merít"
            case .other: "Valami más nem stimmel"
            }
        }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var category = Category.ui
    @State private var tried = ""
    @State private var wrong = ""
    @State private var sendsDevice = true
    @State private var isSending = false

    var body: some View {
        Form {
            if !app.core.account.isSignedIn {
                Section {
                    Label(app.core.account.isAvailable
                        ? "Hibajelentést csak bejelentkezve lehet küldeni."
                        : "Ebből a változatból nem lehet hibajelentést küldeni.", systemImage: "info.circle").labelStyle(.note)
                    // Right here: going back for it would lose what is written below.
                    if app.core.account.isAvailable { BusyButton("Bejelentkezés Google-fiókkal") { await app.signInWithGoogle() } }
                }
            }
            Picker("Mi történt?", selection: $category) { ForEach(Category.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
            Section(titled: "Mi volt előtte?") { TextField("Például a Blaha Lujza tér megnyitása", text: $tried, axis: .vertical).lineLimit(2...6) }
            Section(titled: "Mi romlott el?") { TextField("Például üres maradt a képernyő", text: $wrong, axis: .vertical).lineLimit(2...6) }
            Section {
                Toggle("Készülék és rendszer típusa", isOn: $sendsDevice)
            } footer: {
                Text(app.core.account.isSignedIn ? "\(device)\nA jelentés a bejelentkezett fiókból érkezik." : device)
            }
        }
        .compactPage()
        .settles([app.core.account.isSignedIn, isSending])
        .navigationTitle("Hibajelentés")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(action: send) { Text("Küldés").busy(isSending) }.disabled(isSending || !isComplete)
            }
        }
    }

    private var isComplete: Bool {
        app.core.account.isSignedIn && ![tried, wrong].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var device: String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(model), iOS \(UIDevice.current.systemVersion), VezBusz \(SettingsScreen.version)"
    }

    private func send() {
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await app.core.backend.report(BugReport(
                    category: category.rawValue, whatTried: tried.trimmingCharacters(in: .whitespacesAndNewlines),
                    whatWrong: wrong.trimmingCharacters(in: .whitespacesAndNewlines),
                    deviceInfo: sendsDevice ? device : nil, logs: nil, appVersion: "ios-\(SettingsScreen.version)"
                ))
                app.say("Elküldve.")
                dismiss()
            } catch {
                app.fail(error)
            }
        }
    }
}
