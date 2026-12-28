import SwiftUI
import VeszBuszCore
import VeszBuszShared

/// An invite that waits for the rider's own trip to start.
struct PendingInviteCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let invite = app.core.share.pendingInvite, app.isRiding {
            NoteCard(
                title: invite.fromName.isEmpty ? "Meghívó közös útra" : "\(invite.fromName) közös útra hív",
                text: "A mostani úttal is lehet csatlakozni.", symbol: "person.3.fill"
            ) {
                Button("Megnyitás") { app.present(.invite(invite)) }.mainButton()
                Button("Most nem") { app.core.share.pendingInvite = nil }.sideButton()
            }
        }
    }
}

/// The group trip this ride is part of: who else is in it, and who gets there next.
struct GroupTripCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.now) private var now

    var body: some View {
        if let group = app.core.share.group {
            let members = members
            Button { app.present(.group(token: group.token)) } label: {
                HStack(spacing: 12) {
                    if !members.isEmpty {
                        HStack(spacing: -10) {
                            ForEach(members.prefix(3)) { member in
                                Avatar(name: member.name, url: nil, size: 30)
                                    .overlay { Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2) }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(members.count > 1 ? "Közös út, \(members.count) fő" : "Közös út").font(.subheadline.weight(.semibold))
                        Text(next(members)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .card()
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var members: [GroupMember] {
        let share = app.core.share
        guard case .active(_, _, let members) = GroupState(share.groupView, nowMs: now.epochMs, myShareToken: share.token) else { return [] }
        return members
    }

    private func next(_ members: [GroupMember]) -> String {
        guard app.core.share.groupView != nil else { return "Kapcsolódás a többiekhez" }
        let others = members.filter { !$0.isMe }
        guard !others.isEmpty else { return "Még senki sem csatlakozott." }
        guard let next = others.first(where: { !$0.hasArrived && $0.arrivalMs != nil }), let trip = next.state.trip, let arrival = next.arrivalMs else {
            return others.allSatisfy(\.hasArrived) ? "A többiek már megérkeztek." : "A többiekről még nincs adat."
        }
        return "\(next.name) (\(trip.route.short)) \(Budapest.clock(Date(epochMs: arrival)))-kor ér oda"
    }
}
