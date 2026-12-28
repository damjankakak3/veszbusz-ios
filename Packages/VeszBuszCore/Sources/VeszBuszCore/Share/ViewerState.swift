import Foundation

/// A shared trip as the in-app viewer shows it. Same rules as the web viewer.
public enum ViewerState: Hashable, Sendable {
    case loading
    /// The link works, the phone has not sent its first update yet.
    case waiting
    case ended
    case trip(ViewerTrip)

    /// No update for this long makes a live trip stale.
    public static let staleAfterMs = 3 * 60_000

    public init(_ view: PublicShareView?, nowMs: Int) {
        guard let view else { self = .loading; return }
        if view.isEnded { self = .ended; return }
        guard let snapshot = view.snapshot else { self = view.isArrived ? .ended : .waiting; return }
        self = snapshot.legs.isEmpty ? .waiting : .trip(ViewerTrip(view, snapshot, nowMs: nowMs))
    }

    public var trip: ViewerTrip? {
        if case .trip(let trip) = self { return trip }
        return nil
    }
}

public enum ViewerMode: Sendable, Hashable { case live, schedule, arrived }
public enum ViewerStopState: Sendable, Hashable { case passed, current, upcoming, destination }
public enum RideStatus: Sendable, Hashable { case done, current, upcoming }

public struct ViewerStop: Hashable, Sendable {
    public var name: String
    public var timeMs: Int?
    public var state: ViewerStopState
    public var minutesFromNow: Int?

    /// Still minutes away: heading there, not standing there.
    public var isApproaching: Bool { state == .current && (minutesFromNow ?? 0) > 1 }
}

public struct ViewerChainLeg: Hashable, Sendable {
    public var route: ShareRoute
    public var done: Bool
    public var current: Bool
}

public struct ViewerCandidate: Hashable, Sendable {
    public var route: ShareRoute
    public var departureMs: Int?
    public var live: Bool
    public var minutes: Int?
}

public struct ViewerTransfer: Hashable, Sendable {
    public var atStop: String
    public var waiting: Bool
    public var candidates: [ViewerCandidate]
}

/// The change after a ride; `now` when the rider is waiting for the next one.
public struct ViewerRideTransfer: Hashable, Sendable {
    public var now: Bool
    public var waitMinutes: Int?
}

/// One ride of the journey.
public struct ViewerRide: Hashable, Sendable {
    public var route: ShareRoute
    /// Nil when it is just the alighting stop.
    public var headsign: String?
    public var board: String
    public var alight: String
    public var status: RideStatus
    public var departureMs: Int?
    public var arrivalMs: Int?
    public var rideMinutes: Int?
    /// Ride in progress: stops and minutes to its alighting stop.
    public var stopsLeft: Int?
    public var minutesLeft: Int?
    /// Other rides: stops travelled, when known.
    public var stopCount: Int?
    public var leavesInMinutes: Int?
    public var transferAfter: ViewerRideTransfer?
}

public struct ViewerAlternative: Hashable, Sendable {
    public var routes: [String]
    public var endStop: String
    public var etaMs: Int?
}

public struct ViewerTrip: Hashable, Sendable {
    public var mode: ViewerMode
    /// A live trip without an update for a while: the phone may be offline.
    public var stale: Bool
    public var updatedAtMs: Int
    /// Whole minutes since the last update.
    public var ageMinutes: Int
    public var endedAtMs: Int?
    public var finalName: String
    public var etaMs: Int?
    public var minutesLeft: Int?
    public var delayMinutes: Int?
    public var route: ShareRoute
    public var headsign: String
    public var riding: Bool
    public var stops: [ViewerStop]
    public var currentIndex: Int
    public var destinationIndex: Int
    public var stopsLeft: Int?
    public var nextMinutes: Int?
    public var progress: Double
    /// Route chain of routines and multi-ride trips; empty for a single ride.
    public var chain: [ViewerChainLeg]
    public var transfer: ViewerTransfer?
    public var totalMinutes: Int?
    public var rides: [ViewerRide]
    /// First departure to final arrival.
    public var journeyMinutes: Int?
    /// Other ways the routine can still end.
    public var alternatives: [ViewerAlternative]

    public init(_ view: PublicShareView, _ s: ShareSnapshot, nowMs: Int) {
        let legIndex = Self.currentLegIndex(s)
        let leg = s.legs[legIndex]
        let model = LegModel(leg)
        let arrived = view.isArrived
        let eta = Self.finalEta(s)
        let isRiding = s.phase == "riding" && !arrived
        let firstDeparture = shareTimeMs(s.legs[0].departure)
        func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }

        mode = arrived ? .arrived : s.live ? .live : .schedule
        updatedAtMs = view.updatedAt ?? nowMs
        ageMinutes = ((nowMs - updatedAtMs) / 60_000).atLeast(0)
        stale = !arrived && s.live && nowMs - updatedAtMs >= ViewerState.staleAfterMs
        endedAtMs = view.endedAt
        finalName = s.final?.stopName ?? leg.alight
        etaMs = eta
        minutesLeft = eta.map { Self.minutes(from: nowMs, to: $0) }
        delayMinutes = (s.final?.delaySec ?? leg.delaySec).map { VeszBuszCore.delayMinutes(seconds: $0) }
        route = leg.route
        headsign = leg.headsign.ifBlank(leg.alight)
        riding = isRiding
        stops = isRiding ? leg.stops.enumerated().map { i, stop in
            ViewerStop(
                name: stop.name, timeMs: stop.timeMs,
                state: i < model.current ? .passed : i == model.current ? .current : i == model.destination ? .destination : .upcoming,
                minutesFromNow: stop.timeMs.map { Self.minutes(from: nowMs, to: $0) }
            )
        } : []
        currentIndex = model.current
        destinationIndex = model.destination
        stopsLeft = isRiding ? (model.destination - model.current).atLeast(0) : nil
        nextMinutes = isRiding && model.current < model.destination
            ? leg.stops[safe: model.current + 1]?.timeMs.map { Self.minutes(from: nowMs, to: $0).atLeast(0) } : nil
        progress = Self.progress(leg, model, nowMs)
        chain = s.kind == "routine" || s.legs.count > 1 ? s.legs.enumerated().map { index, leg in
            ViewerChainLeg(route: leg.route, done: leg.status == "done", current: index == legIndex)
        } : []
        transfer = s.phase == "transfer" || s.phase == "waiting" ? s.transfer.map { transfer in
            ViewerTransfer(atStop: transfer.atStop, waiting: s.phase == "waiting", candidates: transfer.candidates.map {
                let departure = shareTimeMs($0.departure)
                return ViewerCandidate(
                    route: $0.route, departureMs: departure, live: $0.live,
                    minutes: departure.map { Self.minutes(from: nowMs, to: $0) }
                )
            })
        } : nil
        totalMinutes = arrived ? positive(view.endedAt.flatMap { end in firstDeparture.map { Self.minutes(from: $0, to: end) } }) : nil
        rides = Self.rides(s, nowMs)
        journeyMinutes = positive(eta.flatMap { eta in firstDeparture.map { Self.minutes(from: $0, to: eta) } })
        alternatives = (s.alternatives ?? []).map {
            ViewerAlternative(routes: $0.routeChain, endStop: $0.endStop, etaMs: shareTimeMs($0.eta))
        }
    }

    /// Between rides: the one to leave next, unless the transfer already lists the departures.
    public var nextRide: ViewerRide? {
        guard !riding, transfer == nil, mode != .arrived else { return nil }
        return rides.first { $0.status == .upcoming && $0.departureMs != nil }
    }

    // MARK: Rides

    private static func rides(_ s: ShareSnapshot, _ nowMs: Int) -> [ViewerRide] {
        legRides(s, nowMs).reduce(into: []) { out, ride in
            if let previous = out.last, continues(previous, ride) {
                out[out.lastIndex] = merge(previous, ride, nowMs)
            } else {
                out.append(ride)
            }
        }
    }

    /// Stop-to-stop pieces of one line ("7 A → B", "7 B → C") are one ride:
    /// same line and direction, leaving where the last ended, with no wait.
    private static func continues(_ a: ViewerRide, _ b: ViewerRide) -> Bool {
        a.route.short == b.route.short && a.alight == b.board && a.transferAfter?.waitMinutes == nil
            && (a.headsign == nil || b.headsign == nil || a.headsign == b.headsign || a.headsign == b.alight)
    }

    private static func merge(_ a: ViewerRide, _ b: ViewerRide, _ nowMs: Int) -> ViewerRide {
        let status: RideStatus = a.status == b.status && a.status != .current ? a.status : .current
        func left(_ ride: ViewerRide) -> Int? {
            switch ride.status {
            case .done: 0
            case .current: ride.stopsLeft
            case .upcoming: ride.stopCount
            }
        }
        func sum(_ x: Int?, _ y: Int?) -> Int? { x.flatMap { x in y.map { x + $0 } } }
        func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
        let current = status == .current
        return ViewerRide(
            route: a.route, headsign: b.headsign, board: a.board, alight: b.alight, status: status,
            departureMs: a.departureMs, arrivalMs: b.arrivalMs,
            rideMinutes: positive(a.departureMs.flatMap { from in b.arrivalMs.map { minutes(from: from, to: $0) } }),
            stopsLeft: current ? sum(left(a), left(b)) : nil,
            minutesLeft: current ? positive(b.arrivalMs.map { minutes(from: nowMs, to: $0) }) : nil,
            stopCount: current ? nil : sum(a.stopCount, b.stopCount),
            leavesInMinutes: status == .upcoming ? a.leavesInMinutes : nil,
            transferAfter: b.transferAfter
        )
    }

    private static func legRides(_ s: ShareSnapshot, _ nowMs: Int) -> [ViewerRide] {
        func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
        return s.legs.enumerated().map { i, leg in
            let departure = shareTimeMs(leg.departure), arrival = shareTimeMs(leg.arrival)
            let status: RideStatus = leg.status == "current" ? .current : leg.status == "done" ? .done : .upcoming
            let model = LegModel(leg)
            return ViewerRide(
                route: leg.route,
                headsign: leg.headsign == leg.alight ? nil : leg.headsign.nonBlank,
                board: leg.board, alight: leg.alight, status: status,
                departureMs: departure, arrivalMs: arrival,
                rideMinutes: positive(departure.flatMap { from in arrival.map { minutes(from: from, to: $0) } }),
                stopsLeft: status == .current && !leg.stops.isEmpty ? (model.destination - model.current).atLeast(0) : nil,
                minutesLeft: status == .current ? positive(arrival.map { minutes(from: nowMs, to: $0) }) : nil,
                // Written by whoever made the link: a wild number must not stop the app.
                stopCount: status == .current ? nil : positive(leg.stopCount).map { min($0, 500) },
                leavesInMinutes: status == .upcoming ? positive(departure.map { minutes(from: nowMs, to: $0) }) : nil,
                transferAfter: s.legs[safe: i + 1].map { next in
                    ViewerRideTransfer(
                        now: leg.status == "done" && next.status == "upcoming",
                        waitMinutes: positive(arrival.flatMap { from in
                            shareTimeMs(next.departure).map { minutes(from: from, to: $0) }
                        })
                    )
                }
            )
        }
    }

    // MARK: Helpers

    /// The ride on now; between rides the next one; after the last, the last.
    public static func currentLegIndex(_ s: ShareSnapshot) -> Int {
        s.legs.firstIndex { $0.status == "current" } ?? s.legs.firstIndex { $0.status == "upcoming" } ?? s.legs.lastIndex
    }

    public static func finalEta(_ s: ShareSnapshot) -> Int? {
        if let eta = shareTimeMs(s.final?.eta) { return eta }
        guard let last = s.legs.last else { return nil }
        return shareTimeMs(last.arrival) ?? last.stops[safe: LegModel(last).destination]?.timeMs
    }

    private static func progress(_ leg: ShareLeg, _ model: LegModel, _ nowMs: Int) -> Double {
        if leg.status == "current", let departure = shareTimeMs(leg.departure), let arrival = shareTimeMs(leg.arrival),
           arrival > departure {
            return (Double(nowMs - departure) / Double(arrival - departure)).clamped(to: 0...1)
        }
        if leg.status == "done" { return 1 }
        return model.destination > 0 ? (Double(model.current) / Double(model.destination)).clamped(to: 0...1) : 0
    }

    /// Whole minutes, rounded like the web viewer.
    public static func minutes(from: Int, to: Int) -> Int { ((Double(to) - Double(from)) / 60_000).roundedInt }

    private struct LegModel {
        let current: Int, destination: Int

        init(_ leg: ShareLeg) {
            let last = (leg.stops.count - 1).atLeast(0)
            let index = leg.currentStopIndex ?? leg.stops.firstIndex { $0.state == "current" } ?? 0
            current = index.clamped(to: 0...last)
            destination = leg.stops.firstIndex { $0.state == "destination" } ?? last
        }
    }
}

// MARK: Group trips

public struct GroupMember: Hashable, Sendable, Identifiable {
    public var token: String
    public var name: String
    public var isMe: Bool
    public var owner: Bool
    public var state: ViewerState

    public var id: String { token }

    public var hasArrived: Bool { state.trip?.mode == .arrived }
    public var arrivalMs: Int? {
        state.trip.flatMap { $0.mode == .arrived ? $0.endedAtMs : $0.etaMs }
    }
}

public enum GroupState: Hashable, Sendable {
    case loading
    case ended
    /// `commonFinal`: everyone heads to the same stop, shown once on top.
    /// Members with the soonest arrival first, those without data last.
    case active(commonFinal: String?, firstArrivalMs: Int?, members: [GroupMember])

    public init(_ view: PublicGroupView?, nowMs: Int, myShareToken: String?) {
        guard let view else { self = .loading; return }
        guard !view.isEnded, let entries = view.members, !entries.isEmpty else { self = .ended; return }
        let members = entries.map {
            GroupMember(
                token: $0.token, name: $0.name, isMe: $0.token == myShareToken, owner: $0.owner ?? false,
                state: ViewerState($0.share, nowMs: nowMs)
            )
        }
        let trips = members.compactMap(\.state.trip)
        let finals = Set(trips.map(\.finalName))
        self = .active(
            commonFinal: finals.count == 1 && trips.count == members.count ? finals.first : nil,
            firstArrivalMs: members.compactMap(\.arrivalMs).min(),
            members: members.stableSorted { a, b in
                let x = a.arrivalMs ?? .max, y = b.arrivalMs ?? .max
                if x != y { return x < y }
                return a.name == b.name ? nil : a.name < b.name
            }
        )
    }
}
