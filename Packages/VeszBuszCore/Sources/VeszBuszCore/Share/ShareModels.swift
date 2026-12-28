import Foundation

// Wire format of the live-share server. Stop-level only: there is deliberately
// no field for coordinates, plates or names.

public struct ShareSnapshot: Hashable, Sendable, Codable {
    public var v = 1
    public var kind: String
    public var updatedAt: String
    public var live: Bool
    public var phase: String
    public var final: ShareFinal?
    public var legs: [ShareLeg]
    public var transfer: ShareTransfer? = nil
    public var alternatives: [ShareAlternative]? = nil
}

public struct ShareFinal: Hashable, Sendable, Codable {
    public var stopName: String
    public var eta: String?
    public var delaySec: Int?
}

public struct ShareRoute: Hashable, Sendable, Codable {
    public var short: String
    public var color: String?
    public var textColor: String?
    public var type: String?
}

public struct ShareStop: Hashable, Sendable, Codable {
    public var name: String
    public var scheduled: String?
    public var predicted: String?
    public var state: String

    public var timeMs: Int? { shareTimeMs(predicted) ?? shareTimeMs(scheduled) }
}

public struct ShareLeg: Hashable, Sendable, Codable {
    public var route: ShareRoute
    public var headsign: String
    public var board: String
    public var alight: String
    public var status: String
    public var departure: String?
    public var arrival: String?
    public var delaySec: Int?
    public var stops: [ShareStop]
    public var currentStopIndex: Int?
    /// Stops travelled on a leg without a stop list.
    public var stopCount: Int? = nil
}

public struct ShareTransfer: Hashable, Sendable, Codable {
    public var atStop: String
    public var candidates: [ShareTransferCandidate]
}

public struct ShareTransferCandidate: Hashable, Sendable, Codable {
    public var route: ShareRoute
    public var departure: String?
    public var live: Bool
}

public struct ShareAlternative: Hashable, Sendable, Codable {
    public var routeChain: [String]
    public var endStop: String
    public var eta: String?
}

/// Milliseconds since 1970 of an ISO time in a snapshot.
public func shareTimeMs(_ iso: String?) -> Int? { Date(iso: iso)?.epochMs }

/// What the server tells anyone holding the link.
public struct PublicShareView: Hashable, Sendable, Codable {
    public var status: String
    public var updatedAt: Int?
    public var endedAt: Int?
    public var snapshot: ShareSnapshot?
    /// The server's clock when it answered; a phone may run minutes off.
    public var serverTime: Int?

    public var isArrived: Bool { status == "arrived" }
    /// Unknown, stopped and expired links all read as ended.
    public var isEnded: Bool { status != "active" && !isArrived }
}

/// A group trip: one entry per member still travelling or just arrived.
public struct PublicGroupView: Hashable, Sendable, Codable {
    public struct Member: Hashable, Sendable, Codable {
        public var token: String
        public var name: String
        public var owner: Bool?
        public var share: PublicShareView
    }

    public var status: String
    public var members: [Member]?
    public var serverTime: Int?

    public var isEnded: Bool { status != "active" }
}
