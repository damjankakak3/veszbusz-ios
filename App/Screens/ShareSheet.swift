import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// Starts sharing the ride, or shows that it is shared.
struct LiveShareButton: View {
    @Environment(AppModel.self) private var app
    var isInToolbar = false
    @State private var isOpen = false

    var body: some View {
        let share = app.core.share
        Group {
            if isInToolbar {
                Button("Élő megosztás", systemImage: symbol) { isOpen = true }
            } else {
                Button { isOpen = true } label: {
                    FloatingSymbol(symbol, isOn: share.isActive)
                }
                .buttonStyle(.plain)
                .glass(.circle, interactive: true)
                .accessibilityLabel(share.isActive ? "Megosztás aktív" : "Élő megosztás")
                .accessibilityShowsLargeContentViewer { Label("Élő megosztás", systemImage: symbol) }
            }
        }
        .sheet(isPresented: $isOpen) { ShareSheet().notices(isOpen: isOpen) }
    }

    private var symbol: String { app.core.share.isActive ? "person.2.fill" : "square.and.arrow.up" }
}

private struct ShareSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false
    @State private var sending: Set<String> = []
    @State private var picksGroup = false

    var body: some View {
        NavigationStack {
            Form {
                switch app.core.share.state {
                case .active(let url): active(url)
                default: intro
                }
            }
            .compactPage()
            .settles([app.core.share.isActive, app.core.share.group == nil, app.core.friends.isAvailable, isBusy])
            .settles([app.core.friends.friends.count, app.core.share.sharedWith.count, sending.count])
            .navigationTitle("Élő megosztás")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Bezárás", systemImage: "xmark") { dismiss() } } }
            .navigationDestination(isPresented: $picksGroup) { GroupPicker() }
        }
        .presentationDetents([.medium, .large])
        .task { if app.core.account.isSignedIn { try? await app.core.friends.refresh() } }
    }

    @ViewBuilder
    private var intro: some View {
        Section {
            Text("Aki megkapja a linket, látja, hol tart a járat, és mikor ér oda. A telefon pontos helyzete nem látszik, és a link az út végén lejár.")
            if !app.location.isAllowed { needsLocation }
            Button {
                Task {
                    isBusy = true
                    do { _ = try await app.share() } catch { app.fail(error) }
                    isBusy = false
                }
            } label: {
                HStack {
                    Label("Megosztás indítása", systemImage: "location.fill")
                    if isBusy { Spacer(); ProgressView() }
                }
            }
            .disabled(isBusy)
        }
    }

    private var needsLocation: some View {
        Text("Helyhozzáférés nélkül a megosztás csak addig frissül, amíg az app nyitva van.")
    }

    @ViewBuilder
    private func active(_ url: String) -> some View {
        let share = app.core.share, friends = app.core.friends
        Section {
            if let link = URL(string: url) {
                ShareLink(item: link) { Label("Link küldése", systemImage: "square.and.arrow.up") }
            }
            Button("Link másolása", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = url
                app.say("A link a vágólapon van.")
            }
        } header: {
            Text("Megosztva").textCase(nil)
        } footer: {
            if !app.location.isAllowed { needsLocation }
        }
        if friends.isAvailable {
            Section {
                ForEach(friends.friends) { friend in
                    Button { send(to: friend) } label: {
                        HStack(spacing: 12) {
                            Avatar(name: friend.name, url: friend.photoUrl)
                            Text(friend.name).foregroundStyle(Color.primary)
                            Spacer()
                            if share.sharedWith.contains(friend.uid) {
                                Image(systemName: "checkmark").foregroundStyle(Color.brand).accessibilityLabel("Elküldve")
                            } else if sending.contains(friend.uid) {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(share.sharedWith.contains(friend.uid) || sending.contains(friend.uid))
                }
                NavigationLink { FriendsScreen() } label: {
                    Label(friends.friends.isEmpty ? "Ismerős hozzáadása" : "Ismerősök kezelése", systemImage: "person.badge.plus")
                }
            } header: {
                Text("Küldés ismerősnek").textCase(nil)
            } footer: {
                Text("Az ismerős az androidos appban kap értesítést. Ha iPhone-ja van, küldd el neki a linket.")
            }
        }
        Section {
            if let group = share.group {
                Button("Közös út megnyitása", systemImage: "person.3.fill") {
                    dismiss()
                    app.present(.group(token: group.token))
                }
                Button("Ismerős meghívása", systemImage: "person.badge.plus") { picksGroup = true }
            } else {
                Button("Közös út indítása", systemImage: "person.3.fill") { picksGroup = true }
            }
        } footer: {
            Text("Közös úton egy nézetben látszik, ki hol jár, és ki ér oda előbb.")
        }
        Section {
            Button("Megosztás leállítása", systemImage: "stop.circle", role: .destructive) { app.stopSharing() }
        }
    }

    private func send(to friend: Friend) {
        guard let trip = app.core.share.handoff else { return }
        sending.insert(friend.uid)
        Task {
            defer { sending.remove(friend.uid) }
            do {
                guard try await app.core.friends.share(trip, with: [friend.uid]) > 0 else {
                    // No longer friends, most likely.
                    try? await app.core.friends.refresh()
                    throw APIError.rejected("Nem sikerült elküldeni, próbáld újra.")
                }
                app.core.share.markShared(with: [friend.uid], token: trip.token)
                app.say("Elküldve: \(friend.name)")
            } catch {
                app.fail(error)
            }
        }
    }
}

extension AppModel {
    /// The name others see on a group trip; empty for a guest, who has to type one.
    var myName: String {
        let user = core.account.user
        return user?.name?.trimmingCharacters(in: .whitespaces).nilIfEmpty
            ?? user?.email?.split(separator: "@").first.map(String.init) ?? ""
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Starts a group trip and invites friends or anyone with a link.
private struct GroupPicker: View {
    static let maxMembers = 10

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked: Set<String> = []
    @State private var isBusy = false

    var body: some View {
        let share = app.core.share, friends = app.core.friends
        let room = Self.maxMembers - (share.group == nil ? 1 : share.groupView?.members?.count ?? 1)
        Form {
            if share.group == nil {
                Section(titled: "Név a közös úton") { TextField("Név", text: $name).textContentType(.givenName) }
            } else if let link = share.groupInvite?.url {
                Section {
                    ShareLink(item: link) { Label("Meghívó küldése linkben", systemImage: "square.and.arrow.up") }
                } footer: {
                    Text("A link iPhone-on nyílik meg. " + (friends.isAvailable && !friends.friends.isEmpty
                        ? "Androidos ismerőst a lenti listából hívj meg."
                        : "Androidos ismerőst előbb vegyél fel a Beállításokban, az Ismerősöknél."))
                }
            }
            if friends.isAvailable, !friends.friends.isEmpty {
                Section {
                    ForEach(friends.friends) { friend in
                        Button {
                            if picked.remove(friend.uid) == nil, picked.count < room { picked.insert(friend.uid) }
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(name: friend.name, url: friend.photoUrl)
                                Text(friend.name).foregroundStyle(Color.primary)
                                Spacer()
                                Image(systemName: picked.contains(friend.uid) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.brand)
                            }
                        }
                        .accessibilityAddTraits(picked.contains(friend.uid) ? .isSelected : [])
                    }
                } header: {
                    Text("Válassz ismerőst").textCase(nil)
                } footer: {
                    Text(room > 0
                        ? "Akit kiválasztasz, értesítést kap az androidos appban. iPhone-ra linket küldj. Egy közös útban legfeljebb \(Self.maxMembers) fő lehet."
                        : "A közös út megtelt: legfeljebb \(Self.maxMembers) fő lehet benne.")
                }
            }
        }
        .compactPage()
        .settles([share.group == nil, share.groupInvite == nil, friends.friends.isEmpty])
        .navigationTitle("Közös út")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(share.group == nil ? "Indítás" : "Meghívás") { Task { await go() } }
                    .disabled(isBusy || (share.group != nil && picked.isEmpty) || (share.group == nil && name.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .onAppear { if name.isEmpty { name = app.myName } }
    }

    private func go() async {
        isBusy = true
        defer { isBusy = false }
        do {
            if app.core.share.group == nil { _ = try await app.core.share.startGroup(name: name) }
            guard !picked.isEmpty, let invite = app.core.share.groupInvite else { return }
            let sent = try await app.core.friends.invite(Array(picked), to: invite)
            if sent < picked.count { try? await app.core.friends.refresh() }
            guard sent > 0 else { throw APIError.rejected("Nem sikerült elküldeni, próbáld újra.") }
            app.say(sent == picked.count ? "Meghívó elküldve." : "Meghívó elküldve (\(sent)/\(picked.count)). A többiek már nincsenek az ismerősök között.")
            dismiss()
        } catch {
            app.fail(error)
        }
    }
}

struct Avatar: View {
    let name: String
    let url: String?
    var size = 34.0
    var tint = Color.brandFill

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Text(name.first.map { String($0).uppercased() } ?? "?")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(tint.gradient)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}
