import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// First launch: what the app does, then the two permissions, asked in context.
struct WelcomeScreen: View {
    private struct Page: Identifiable {
        var symbol: String
        var title: String
        var text: String
        var id: String { title }
    }

    private static let pages = [
        Page(symbol: "bus.fill", title: "Élő indulások egy pillantásra", text: "Megnyitás után rögtön ott vannak az indulások. Nem kell hozzá útvonalat tervezni, se célt beírni."),
        Page(symbol: "star.fill", title: "Kedvenc megállók mindig kéznél", text: "Egy csillag, és a megálló indulásai a kezdőlapra kerülnek. Van widget is, azzal még az app se kell."),
        Page(symbol: "location.fill", title: "Melyik busz megy innen?", text: "Az app megkeresi a legközelebbi megállókat, és mutatja az összes járatot, ami onnan indul."),
        Page(symbol: "bell.badge.fill", title: "Élő követés útközben", text: "Megkeresi a járatot, a zárolási képernyőn mutatja az érkezést, és leszállás előtt jelez."),
    ]

    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var page: String? = Self.pages[0].id
    /// Nil until the rider answered.
    @State private var hasLocation: Bool?
    @State private var hasNotifications: Bool?
    private static let permissions = "permissions"

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                // Not lazy: on iOS 18 a lazy stack leaves a page it has just let go lying over the next one.
                HStack(spacing: 0) {
                    ForEach(Self.pages) { show($0).containerRelativeFrame(.horizontal) }
                    asking.containerRelativeFrame(.horizontal).id(Self.permissions)
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            HStack(spacing: 8) {
                ForEach(ids, id: \.self) { id in
                    Capsule().fill(id == page ? AnyShapeStyle(Color.brand) : AnyShapeStyle(.quaternary)).frame(width: id == page ? 22 : 8, height: 8)
                }
            }
            .animation(.snappy, value: page)
            .padding(.bottom, 22)
            .accessibilityHidden(true)
            Button { next() } label: { Text(isLast ? "Kezdés" : "Tovább").frame(maxWidth: .infinity) }.mainButton().padding(.horizontal, 24)
            Button("Kihagyás") { finish() }.font(.subheadline).padding(14).opacity(isLast ? 0 : 1).disabled(isLast)
        }
        .background(Color(.systemBackground))
        .interactiveDismissDisabled()
        .onChange(of: scenePhase) {
            guard scenePhase == .active, hasNotifications == false else { return }
            Task { hasNotifications = await Notifications.status() == .authorized }
        }
    }

    private var ids: [String] { Self.pages.map(\.id) + [Self.permissions] }
    private var isLast: Bool { page == Self.permissions }

    private func next() {
        guard !isLast, let at = ids.firstIndex(of: page ?? "") else { return finish() }
        withAnimation(.smooth) { page = ids[at + 1] }
    }

    private func finish() { app.core.preferences.onboardingDone = true }

    private func show(_ page: Page) -> some View {
        fitting(alignment: .center, spacing: 18) {
            Group {
                if page.id == Self.pages[0].id {
                    AppIconArt(size: 124)
                } else {
                    Image(systemName: page.symbol)
                        .font(.system(size: 52, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 124, height: 124)
                        .background(Color.brandFill.gradient, in: .rect(cornerRadius: 30, style: .continuous))
                }
            }
                .shadow(color: Color.brandFill.opacity(0.3), radius: 24, y: 12)
                .padding(.bottom, 14)
                .accessibilityHidden(true)
            Text(page.title).font(.largeTitle.weight(.bold)).multilineTextAlignment(.center)
            Text(page.text).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    /// Centred, and scrolls once large text no longer fits.
    private func fitting(alignment: HorizontalAlignment, spacing: Double, @ViewBuilder content: () -> some View) -> some View {
        let column = VStack(alignment: alignment, spacing: spacing, content: content).padding(.horizontal, 28).padding(.vertical, 20)
        return ViewThatFits(in: .vertical) {
            column.padding(.bottom, 60)
            ScrollView { column }
        }
        .frame(maxHeight: .infinity)
    }

    private var asking: some View {
        fitting(alignment: .leading, spacing: 26) {
            Text("Két engedély, és kész").font(.largeTitle.weight(.bold))
            permission(
                "Helymeghatározás", "A közeli megállókhoz, a járat felismeréséhez és az útvonaltervezéshez kell.",
                "location.fill", hasLocation.map { _ in app.location.isReady },
                refusal: app.location.isAllowed ? "A pontos helyzet nincs engedélyezve." : nil
            ) { hasLocation = await app.location.authorize() }
            permission(
                "Értesítések", "Leszállás előtt, és ha forgalmi gond van egy kedvenc megállónál. Reklám nincs.",
                "bell.fill", hasNotifications
            ) { hasNotifications = await app.notifications.authorize() }
            Text("Mindkettőt később is meg lehet adni.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func permission(_ title: String, _ text: String, _ symbol: String, _ granted: Bool?, refusal: String? = nil, ask: @escaping () async -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            SymbolTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                switch granted {
                case true?: Label("Engedélyezve", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand)
                case false?:
                    if let refusal { Text(refusal).font(.footnote) }
                    // The system asks only once, from then on its settings decide.
                    AppSettingsButton().buttonStyle(.bordered).buttonBorderShape(.capsule)
                case nil: Button("Engedélyezés") { Task { await ask() } }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
        }
    }
}
