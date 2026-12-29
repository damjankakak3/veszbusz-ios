import Foundation

/// How far a map has to reach around the spot it shows, so that it can come round as one piece after the phone is turned
/// and never leaves a corner of the page bare.
///
/// The map keeps its place in the hand while the page turns. Then it swings a quarter round, and the spot moves
/// from where it was to where it belongs on the turned page.
public struct MapReach: Equatable, Sendable {
    public typealias Point = SIMD2<Double>
    /// From the spot, with the map upright.
    public private(set) var up = 0.0, down = 0.0, side = 0.0

    /// - Parameters:
    ///   - page: The size of the page on a phone held upright.
    ///   - upright: Where the spot is on that page.
    ///   - lying: Where it is on the page of a phone on its side.
    ///   - panel: What a panel covers there, from the left edge.
    ///   - corner: The radius of the screen's own corners.
    public init(page: Point, upright: Point, lying: Point, panel: Double, corner: Double) {
        let turned = Point(page.y, page.x)
        for way in [1.0, -1] {
            // From upright to its side.
            cover(
                Self.outline(from: Point(panel, 0), to: turned, page: turned, corner: corner), angle: -way * .pi / 2,
                from: way > 0 ? Point(upright.y, page.x - upright.x) : Point(page.y - upright.y, upright.x), to: lying
            )
            // And back.
            cover(
                Self.outline(from: .zero, to: page, page: page, corner: corner), angle: way * .pi / 2,
                from: way > 0 ? Point(page.x - lying.y, lying.x) : Point(lying.y, page.y - lying.x), to: upright
            )
        }
    }

    private mutating func cover(_ outline: [Point], angle: Double, from: Point, to: Point) {
        for step in 0...100 {
            let progress = Double(step) / 100, turn = angle * (1 - progress), spot = from + (to - from) * progress
            for point in outline {
                let off = point - spot, x = off.x * cos(turn) + off.y * sin(turn), y = off.y * cos(turn) - off.x * sin(turn)
                up = max(up, -y)
                down = max(down, y)
                side = max(side, abs(x))
            }
        }
    }

    /// What has to be covered. Where the page ends the screen's corners are round, so there it is a little less.
    private static func outline(from: Point, to: Point, page: Point, corner: Double) -> [Point] {
        var points: [Point] = []
        for x in [from.x, to.x] {
            for y in [from.y, to.y] {
                guard corner > 0, x == 0 || x == page.x, y == 0 || y == page.y else { points.append(Point(x, y)); continue }
                let right = x == 0 ? -1.0 : 1, below = y == 0 ? -1.0 : 1
                for step in 0...9 {
                    let angle = Double(step) * .pi / 18
                    points.append(Point(x - right * corner * (1 - cos(angle)), y - below * corner * (1 - sin(angle))))
                }
            }
        }
        return points
    }
}
