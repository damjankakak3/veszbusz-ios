import SwiftUI
import VeszBuszCore
import VeszBuszShared

extension ShareRoute {
    var badge: RideDisplay.Badge { .init(short, color: color) }
}

private func clock(_ ms: Int?) -> String { ms.map { Budapest.clock(Date(epochMs: $0)) } ?? "–" }

/// Someone else's trip, live.
struct ViewerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.now) private var now
    let token: String
    @State private var view: PublicShareView?
    @State private var isLost = false
    /// How far the phone's clock is behind the server's.
    @State private var skew = 0

    var body: some View {
        NavigationStack {
            ZStack {
                switch ViewerState(view, nowMs: now.epochMs + skew) {
                case .loading: ProgressView().controlSize(.large)
                case .waiting:
                    ContentUnavailableView {
                        ProgressView()
                    } description: {
                        Text("A megosztás elindult, de még nincs adat.")
                    }
                case .ended:
                    ContentUnavailableView("Ez a megosztás véget ért", systemImage: "flag.checkered", description: Text("A követés befejeződött, vagy a link lejárt."))
                case .trip(let trip): ViewerTripView(trip: trip)
                }
            }
            .groupedBackground()
            .settles(view == nil)
            .navigationTitle("Élő követés")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Bezárás", systemImage: "xmark") { dismiss() } } }
            .safeAreaInset(edge: .top) { if isLost { ReconnectingLabel() } }
        }
        .whileVisible(token) {
            #if DEBUG
            if let sample = DebugTour.share(token) { return view = sample }
            #endif
            for await event in app.core.shareClient.watchShare(token) {
                switch event {
                case .update(let new, let receivedAt):
                    withAnimation(view == nil ? nil : .smooth(duration: 0.3)) { view = new }
                    skew = new.serverTime.map { $0 - receivedAt } ?? 0
                    withAnimation { isLost = false }
                case .connection(let lost): withAnimation { isLost = lost }
                }
            }
        }
    }
}

private struct ReconnectingLabel: View {
    var body: some View {
        Label("Kapcsolódás újra", systemImage: "wifi.exclamationmark").font(.footnote.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8).glass()
    }
}

struct ViewerTripView: View {
    let trip: ViewerTrip
    @State private var showsAll = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    // To the terminus the line's direction and the destination are one name.
                    if trip.headsign.headsignEnd == trip.finalName, !textSize.isAccessibilitySize {
                        HStack(spacing: 12) {
                            RouteBadge(trip.route.badge, size: .large)
                            arrival
                        }
                    } else {
                        HStack(spacing: 12) {
                            RouteBadge(trip.route.badge, size: .large)
                            if trip.headsign.headsignEnd != trip.finalName { Text(trip.headsign.headsignEnd).font(.headline).lineLimit(3) }
                        }
                        arrival
                    }
                    if trip.mode != .arrived { ProgressView(value: min(max(trip.progress, 0), 1)).tint(Color(hex: trip.route.badge.color)) }
                    status
                }
                .padding(.vertical, 4)
            } footer: {
                if trip.mode == .schedule { Text("Erre a járatra nincs élő adat. A helyzet a menetrend és a telefon alapján becsült.") }
                if trip.mode == .arrived { Text("A megosztás pár perc múlva bezárul.") }
            }
            if let transfer = trip.transfer { transferSection(transfer) }
            if let next = trip.nextRide { nextSection(next) }
            if !trip.stops.isEmpty { stops }
            if trip.rides.count > 1 { rides }
            if !trip.alternatives.isEmpty {
                Section(titled: "Más lehetőségek") {
                    ForEach(Array(trip.alternatives.enumerated()), id: \.offset) { _, other in
                        LabeledContent("\(other.routes.joined(separator: " › ")) · \(other.endStop)", value: clock(other.etaMs)).font(.subheadline)
                    }
                }
            }
        }
        .compactPage()
        .timelineList()
    }

    private var arrival: some View {
        // Beside the time a very large name would be broken into syllables.
        let isLarge = textSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            VStack(alignment: .leading, spacing: 1) {
                Text(trip.mode == .arrived ? "Megérkezett" : "Érkezés ide").font(.caption).foregroundStyle(.secondary)
                Text(trip.finalName).font(.title2.weight(.bold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: isLarge ? .leading : .trailing, spacing: 1) {
                Text(clock(trip.mode == .arrived ? trip.endedAtMs ?? trip.etaMs : trip.etaMs)).font(.title2.weight(.semibold)).monospacedDigit()
                if trip.mode != .arrived, let left = trip.minutesLeft {
                    // An estimate from the timetable is not a promise.
                    Text((trip.mode == .schedule && left > 0 ? "kb. " : "") + Wording.lead(left)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var status: some View {
        let age = trip.ageMinutes
        return HStack(spacing: 6) {
            LiveMark(live: trip.mode != .schedule)
            switch trip.mode {
            case .arrived: Text(trip.totalMinutes.map { "Az út \(JourneyFormat.minutes($0)) volt" } ?? "Vége az útnak")
            case _ where trip.stale: Text("Utoljára \(age) perce frissült")
            case .live: Text(age == 0 ? "Élő, most frissült" : "Élő, \(age) perce frissült")
            case .schedule: Text(age == 0 ? "Csak menetrend, most frissült" : "Csak menetrend, \(age) perce frissült")
            }
            Spacer()
            // On a timetable ride it would only be the sharer's phone guessing.
            if trip.mode != .schedule, let delay = trip.delayMinutes { DelayText(minutes: delay) }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private func transferSection(_ transfer: ViewerTransfer) -> some View {
        Section(titled: transfer.waiting ? "Indulás innen: \(transfer.atStop)" : "Átszállás itt: \(transfer.atStop)") {
            ForEach(Array(transfer.candidates.enumerated()), id: \.offset) { _, next in
                HStack(spacing: 8) {
                    RouteBadge(next.route.badge)
                    LiveMark(live: next.live)
                    Text(clock(next.departureMs)).monospacedDigit()
                    Spacer()
                    if let minutes = next.minutes { Text(Wording.leadShort(minutes)).fontWeight(.semibold) }
                }
            }
        }
    }

    private func nextSection(_ ride: ViewerRide) -> some View {
        Section(titled: "Innen indul") {
            HStack(spacing: 12) {
                RouteBadge(ride.route.badge)
                Text(ride.board).frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(clock(ride.departureMs)).fontWeight(.semibold).monospacedDigit()
                    if let minutes = ride.leavesInMinutes { Text(Wording.lead(minutes)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func note(_ stop: ViewerStop) -> String? {
        let lead = stop.minutesFromNow.map(Wording.lead)
        return switch stop.state {
        case .current: stop.isApproaching ? ["Ide tart", lead].compactMap(\.self).joined(separator: ", ") : "Most itt jár"
        case .destination: ["Itt száll le", lead].compactMap(\.self).joined(separator: ", ")
        default: lead
        }
    }

    private var stops: some View {
        let from = max(0, trip.currentIndex - 1)
        let all = Array(trip.stops.enumerated()).dropFirst(from)
        let shown = showsAll || all.count <= 6 ? Array(all) : Array(all.prefix(4)) + all.filter { $0.offset == trip.destinationIndex && $0.offset >= from + 4 }
        return Section {
            ForEach(shown, id: \.offset) { index, stop in
                TimelineRow(
                    stop: TimelineStop(
                        id: index, name: stop.name,
                        mark: stop.state == .passed ? .passed : stop.state == .current ? .vehicle : stop.state == .destination ? .destination : .upcoming,
                        time: stop.timeMs.map { Date(epochMs: $0) },
                        note: stop.state == .passed ? nil : note(stop), isStale: trip.stale, isAhead: stop.isApproaching
                    ),
                    color: trip.route.badge.color, isFirst: index == shown.first?.offset, isLast: index == shown.last?.offset
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16))
            }
            if all.count > 6 {
                Button(showsAll ? "Kevesebb" : "Az összes megálló (\(all.count))") { withAnimation { showsAll.toggle() } }.font(.subheadline)
            }
        } header: {
            Text("Megállók").textCase(nil)
        } footer: {
            if let left = trip.stopsLeft, left > 0 { Text("Még \(left) megálló.") }
        }
    }

    private var rides: some View {
        Section {
            ForEach(Array(trip.rides.enumerated()), id: \.offset) { _, ride in
                HStack(alignment: .top, spacing: 12) {
                    RouteBadge(ride.route.badge)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(ride.board) → \(ride.alight)").font(.subheadline.weight(ride.status == .current ? .semibold : .regular))
                        if let headsign = ride.headsign { Text("\(headsign.headsignEnd) felé").font(.caption).foregroundStyle(.secondary) }
                        Text(([clock(ride.departureMs) + " → " + clock(ride.arrivalMs)] + figures(ride)).joined(separator: ", "))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        if let transfer = ride.transferAfter {
                            Label(
                                transfer.now ? "Átszállás most" : transfer.waitMinutes.map { "Átszállás, \($0) perc várakozás" } ?? "Átszállás",
                                systemImage: "figure.walk"
                            )
                            .labelStyle(.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if ride.status == .done { Image(systemName: "checkmark").foregroundStyle(Color.brand).accessibilityLabel("Kész") }
                    if let minutes = ride.leavesInMinutes { Text(Wording.lead(minutes)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
                .opacity(ride.status == .done ? 0.6 : 1)
                .accessibilityElement(children: .combine)
            }
        } header: {
            HStack {
                Text("Az egész út")
                Spacer()
                Text((["\(trip.rides.count) járat"] + [trip.journeyMinutes.map(JourneyFormat.minutes)].compactMap(\.self)).joined(separator: ", "))
            }
            .textCase(nil)
        }
    }

    private func figures(_ ride: ViewerRide) -> [String] {
        ride.status == .current
            ? [ride.stopsLeft.map { "még \($0) megálló" }, ride.minutesLeft.map { "még \(JourneyFormat.minutes($0))" }].compactMap(\.self)
            : [ride.rideMinutes.map(JourneyFormat.minutes), ride.stopCount.map { "\($0) megálló" }].compactMap(\.self)
    }
}

/// Several people's trips together, the soonest arrival first.
struct GroupScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.now) private var now
    @Environment(\.dynamicTypeSize) private var textSize
    let token: String
    @State private var view: PublicGroupView?
    @State private var isLost = false
    /// How far the phone's clock is behind the server's.
    @State private var skew = 0
    @State private var asksToLeave = false

    private var isMine: Bool { app.core.share.group?.token == token }

    var body: some View {
        NavigationStack {
            ZStack {
                switch GroupState(view, nowMs: now.epochMs + skew, myShareToken: app.core.share.token) {
                case .loading: ProgressView().controlSize(.large)
                case .ended:
                    ContentUnavailableView("Ez a közös út véget ért", systemImage: "flag.checkered", description: Text("Mindenki megérkezett, vagy a link lejárt."))
                case .active(let final, _, let members): list(final, members)
                }
            }
            .groupedBackground()
            .settles(view == nil)
            .navigationTitle("Közös út")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Bezárás", systemImage: "xmark") { dismiss() } }
                if isMine, let invite = app.core.share.groupInvite?.url {
                    ToolbarItem(placement: .primaryAction) {
                        if let group = app.core.share.group, group.owner, let link = URL(string: group.url) {
                            Menu("Küldés", systemImage: "square.and.arrow.up") {
                                ShareLink(item: invite) { Label("Útitárs meghívása (iPhone)", systemImage: "person.badge.plus") }
                                ShareLink(item: link) { Label("Link annak, aki csak nézi", systemImage: "eye") }
                            }
                        } else {
                            ShareLink(item: invite) { Label("Ismerős meghívása", systemImage: "person.badge.plus") }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top) { if isLost { ReconnectingLabel() } }
            .navigationDestination(for: String.self) { MemberTrip(token: $0, view: view, skew: skew) }
        }
        .whileVisible(token) {
            #if DEBUG
            if let sample = DebugTour.group(token) { return view = sample }
            #endif
            for await event in app.core.shareClient.watchGroup(token) {
                switch event {
                case .update(let new, let receivedAt):
                    withAnimation(view == nil ? nil : .smooth(duration: 0.3)) { view = new }
                    skew = new.serverTime.map { $0 - receivedAt } ?? 0
                    withAnimation { isLost = false }
                case .connection(let lost): withAnimation { isLost = lost }
                }
            }
        }
    }

    private func list(_ final: String?, _ members: [GroupMember]) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(final == nil ? "Ki hol tart" : "Közös cél").font(.caption).foregroundStyle(.secondary)
                        if let final { Text(final).font(.title2.weight(.bold)).lineLimit(2) }
                    }
                    GroupTrack(members: members, tints: members.tints)
                    if let leader = members.first(where: { $0.arrivalMs != nil }) {
                        let name = leader.isMe ? "te" : leader.name
                        Text(leader.hasArrived ? "Elsőként ért oda: \(name), \(clock(leader.arrivalMs))" : "Első érkező: \(name), \(clock(leader.arrivalMs))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section(titled: "\(members.count) fő") {
                ForEach(members) { member in
                    NavigationLink(value: member.token) { row(member, tint: members.tints[member.token] ?? .brandFill, showsFinal: final == nil) }.disabled(member.state.trip == nil)
                }
            }
            if isMine {
                Button("Kilépés a közös útból", role: .destructive) { asksToLeave = true }
                    .confirmationDialog("Kilépsz a közös útból?", isPresented: $asksToLeave, titleVisibility: .visible) {
                        Button("Kilépés", role: .destructive) {
                            Task { do { try await app.core.share.leaveGroup(); app.say("Sikeres kilépés."); dismiss() } catch { app.fail(error) } }
                        }
                    } message: { Text("A saját követés és megosztás megy tovább.") }
            }
        }
        .compactPage()
    }

    private func row(_ member: GroupMember, tint: Color, showsFinal: Bool) -> some View {
        // Large text gets the whole width under the name: beside the times it would break after three letters.
        let isLarge = textSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Avatar(name: member.name, url: nil, size: 40, tint: tint)
                .overlay(alignment: .bottomTrailing) {
                    if member.hasArrived {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, ArrivalStatus.onTime.color)
                            .background(Circle().fill(Color(.secondarySystemGroupedBackground)).padding(-1.5))
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(member.isMe ? "\(member.name) (te)" : member.name).font(.body.weight(.medium))
                if let trip = member.state.trip {
                    HStack(spacing: 6) {
                        RouteBadge(trip.route.badge, size: .small)
                        Text(place(trip)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if showsFinal, trip.mode != .arrived { Text("Cél: \(trip.finalName)").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                } else {
                    Text(member.state == .ended ? "Már nem oszt meg" : "Még nincs adat").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !isLarge { Spacer(minLength: 4) }
            if let trip = member.state.trip {
                VStack(alignment: isLarge ? .leading : .trailing, spacing: 1) {
                    Text(clock(trip.mode == .arrived ? trip.endedAtMs : trip.etaMs)).font(.headline).monospacedDigit()
                    if trip.mode == .arrived { Text("ott van").font(.caption).foregroundStyle(Color.brand) }
                    else if let left = trip.minutesLeft { Text(Wording.leadShort(left)).font(.caption).foregroundStyle(.secondary) }
                    if trip.mode == .live, let delay = trip.delayMinutes, delay > 1 { DelayText(minutes: delay).font(.caption) }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func place(_ trip: ViewerTrip) -> String {
        if trip.mode == .arrived { return trip.finalName }
        if let transfer = trip.transfer { return transfer.waiting ? "Itt vár: \(transfer.atStop)" : "Átszáll: \(transfer.atStop)" }
        guard let stop = trip.stops[safe: trip.currentIndex] else { return trip.headsign.headsignEnd }
        let left = trip.stopsLeft.flatMap { $0 > 0 ? ", még \($0) megálló" : nil } ?? ""
        return (stop.isApproaching ? "Következő: " : "Most: ") + stop.name + left
    }
}

private extension [GroupMember] {
    /// The rider in the app's green, the others each in their own colour: two of them may share an initial.
    /// By token, not by arrival, so nobody changes colour on the way.
    var tints: [String: Color] {
        let others = filter { !$0.isMe }.map(\.token).sorted()
        let palette: [Color] = [.indigo, .orange, .pink, .teal, .purple, .brown]
        return Dictionary(map { member in
            (member.token, others.firstIndex(of: member.token).map { palette[$0 % palette.count] } ?? .brandFill)
        }) { first, _ in first }
    }
}

/// Everyone on one line towards the flag, each as far as they are on their own trip.
private struct GroupTrack: View {
    let members: [GroupMember]
    let tints: [String: Color]
    private let size = 30.0

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.quaternary).frame(height: 4).padding(.leading, size / 2).padding(.trailing, 26)
            Image(systemName: "flag.checkered").font(.system(size: 17)).foregroundStyle(Color.brand).frame(maxWidth: .infinity, alignment: .trailing)
            // The one ahead is drawn last, on top of the others.
            ForEach(members.reversed()) { member in
                if let trip = member.state.trip {
                    AlongTrack(fraction: member.hasArrived ? 1 : min(max(trip.progress, 0), 1)) {
                        Avatar(name: member.name, url: nil, size: size, tint: tints[member.token] ?? .brandFill)
                            .overlay { Circle().strokeBorder(member.isMe ? Color.primary : Color(.secondarySystemGroupedBackground), lineWidth: 2) }
                    }
                    .padding(.trailing, 26)
                }
            }
        }
        .animation(.smooth, value: members.map { $0.state.trip?.progress })
        .frame(height: size + 4)
        .accessibilityHidden(true)
    }
}

private struct MemberTrip: View {
    @Environment(\.now) private var now
    let token: String
    let view: PublicGroupView?
    let skew: Int

    var body: some View {
        let member = view?.members?.first { $0.token == token }
        Group {
            if let member, case .trip(let trip) = ViewerState(member.share, nowMs: now.epochMs + skew) {
                ViewerTripView(trip: trip)
            } else {
                ContentUnavailableView("Ez a megosztás véget ért", systemImage: "flag.checkered")
            }
        }
        .groupedBackground()
        .navigationTitle(member?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Someone invited this phone's trip into a group.
struct GroupInviteScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.now) private var now
    let invite: GroupInvite
    @State private var name = ""
    @State private var isJoining = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(invite.fromName.isEmpty ? "Meghívó közös útra" : "\(invite.fromName) közös utat indított").font(.title2.weight(.bold))
                        if invite.route != nil || invite.final != nil {
                            Text([invite.route, invite.final].compactMap { $0 }.joined(separator: " → ")).foregroundStyle(.secondary)
                        }
                    }
                }
                if app.isRiding, let ride = app.rideDisplay(now: now) {
                    Section(titled: "Csatlakozás ezzel az úttal") {
                        HStack(spacing: 12) {
                            if let badge = ride.badge { RouteBadge(badge) }
                            Text(ride.title)
                            Spacer()
                            if let arrival = ride.arrival { Text(Budapest.clock(arrival)).monospacedDigit().foregroundStyle(.secondary) }
                        }
                    }
                    Section {
                        TextField("Név", text: $name).textContentType(.givenName)
                    } header: {
                        Text("Név a közös úton").textCase(nil)
                    } footer: {
                        Text("A többiek a nevet, a járatot, a megállókat az időkkel, és azt látják, hol tart az út. Bármikor ki lehet lépni.")
                    }
                    Section {
                        Button { Task { await join() } } label: {
                            Text("Csatlakozás").busy(isJoining).frame(maxWidth: .infinity)
                        }
                        .mainButton()
                        .disabled(isJoining || name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                } else {
                    Section {
                        Text("A csatlakozáshoz előbb indíts el egy követést. A meghívó megvár.")
                        Button("Úton megnyitása", systemImage: "bus.fill") {
                            dismiss()
                            app.tab = .ride
                        }
                    }
                }
            }
            .compactPage()
            .settles([app.isRiding, isJoining])
            .navigationTitle("Közös út")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Without a ride there is nothing to say no to yet: the invite waits, as it says above.
                    if app.isRiding {
                        Button("Most nem") {
                            app.core.share.pendingInvite = nil
                            dismiss()
                        }
                    } else {
                        Button("Bezárás") { dismiss() }
                    }
                }
            }
        }
        .onAppear { if name.isEmpty { name = app.myName } }
    }

    private func join() async {
        isJoining = true
        defer { isJoining = false }
        do {
            try await app.core.share.join(invite, name: name.trimmingCharacters(in: .whitespaces))
            app.present(.group(token: invite.groupToken))
        } catch {
            app.fail(error)
            // Over for good: nothing left to answer.
            if app.core.share.pendingInvite == nil { dismiss() }
        }
    }
}
