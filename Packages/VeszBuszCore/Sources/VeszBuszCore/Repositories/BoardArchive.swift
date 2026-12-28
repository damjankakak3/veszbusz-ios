import Foundation

/// The last departures of the stops looked at, on disk: what the next start of
/// the app shows until fresh ones arrive, and all there is without a network.
actor BoardArchive {
    private static let maxBoards = 24
    /// A live board reaches an hour ahead, one from the timetable to the end of the day.
    private static let keptFor: TimeInterval = 3_600
    private static let timetableKeptFor: TimeInterval = 12 * 3_600

    /// Nil keeps everything in memory.
    private let file: URL?
    private var boards: [String: DepartureBoard]?
    private var writing: Task<Void, Never>?

    init(folder: URL?) { file = folder?.appendingPathComponent("boards.json") }

    private var loaded: [String: DepartureBoard] {
        if let boards { return boards }
        let saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: DepartureBoard].self, from: $0) } ?? [:]
        boards = saved
        return saved
    }

    func save(_ board: DepartureBoard, for id: String) {
        var all = loaded
        all[id] = board
        if all.count > Self.maxBoards, let oldest = all.min(by: { $0.value.loadedAt < $1.value.loadedAt })?.key { all[oldest] = nil }
        boards = all
        // All of them are written each time, and an open board answers twice a minute. The app also asks for it when it is left.
        guard file != nil, writing == nil else { return }
        writing = Task {
            guard (try? await Task.sleep(for: .seconds(120))) != nil else { return }
            write()
        }
    }

    func write() {
        writing?.cancel()
        writing = nil
        guard let file, let boards, let data = try? JSONEncoder().encode(boards) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// What is still true of the last answer, nil when nothing is.
    func board(_ id: String, now: Date = Date()) -> DepartureBoard? {
        guard let board = loaded[id]?.settled(now) else { return nil }
        let age = now.timeIntervalSince(board.loadedAt)
        guard age > -60, age < (board.isTimetable ? Self.timetableKeptFor : Self.keptFor) else { return nil }
        guard age > DepartureBoard.liveFor else { return board }
        // "Nothing leaves" was about the time it was asked.
        return board.upcoming(now).isEmpty ? nil : board
    }
}

extension DepartureBoard {
    /// Predictions say nothing after this; the timetable around them still does.
    static let liveFor: TimeInterval = 600

    /// What can still be said when nothing newer has come: old predictions would count down as if they were live.
    public func settled(_ now: Date) -> DepartureBoard {
        guard !isTimetable, now.timeIntervalSince(loadedAt) > Self.liveFor else { return self }
        var board = self
        board.arrivals = arrivals.map(\.asPlanned)
        board.later = later.map { $0.map(\.asPlanned) }
        return board
    }
}

extension StopArrival {
    /// The timetable's part of a departure.
    public var asPlanned: StopArrival {
        var copy = self
        copy.predictedArrival = nil
        copy.delaySeconds = nil
        copy.status = .unknown
        return copy
    }
}
