import Foundation
import Testing
@testable import VeszBuszCore

struct MapReachTests {
    typealias Point = MapReach.Point

    /// Every point of the page, all the way round, on both sides and back.
    @Test(arguments: [
        (Point(402, 874), 62.0, 34.0), (Point(440, 956), 62, 34), (Point(390, 844), 47, 34), (Point(375, 812), 50, 34), (Point(375, 667), 20, 0),
    ])
    func `A turning map never leaves the page bare`(page: Point, top: Double, foot: Double) {
        let isRound = top > 24, upright = Point(page.x / 2, (top + page.y - 250 - foot) / 2)
        let lying = Point((380 + page.y) / 2, (page.x - (isRound ? 20 : 0)) / 2)
        let reach = MapReach(page: page, upright: upright, lying: lying, panel: 380, corner: isRound ? 50 : 0)

        func bare(_ size: Point, left: Double, angle: Double, from: Point, to: Point) -> Double {
            var worst = 0.0
            for step in 0...77 {
                let progress = Double(step) / 77, turn = angle * (1 - progress), spot = from + (to - from) * progress
                for x in stride(from: left, through: size.x, by: 19) {
                    for y in stride(from: 0, through: size.y, by: 19) {
                        // Behind the round corners there is no screen.
                        let inX = min(x, size.x - x), inY = min(y, size.y - y)
                        if isRound, inX < 50, inY < 50, hypot(50 - inX, 50 - inY) > 50 { continue }
                        let off = Point(x, y) - spot
                        let across = off.x * cos(turn) + off.y * sin(turn), along = off.y * cos(turn) - off.x * sin(turn)
                        worst = max(worst, abs(across) - reach.side, -along - reach.up, along - reach.down)
                    }
                }
            }
            return worst
        }
        let turned = Point(page.y, page.x), quarter = Double.pi / 2
        #expect(bare(turned, left: 380, angle: -quarter, from: Point(upright.y, page.x - upright.x), to: lying) < 1)
        #expect(bare(turned, left: 380, angle: quarter, from: Point(page.y - upright.y, upright.x), to: lying) < 1)
        #expect(bare(page, left: 0, angle: quarter, from: Point(page.x - lying.y, lying.x), to: upright) < 1)
        #expect(bare(page, left: 0, angle: -quarter, from: Point(lying.y, page.y - lying.x), to: upright) < 1)
        // Not larger than that takes either: all of it has to be drawn.
        #expect(reach.up + reach.down < page.y * 1.4)
        #expect(reach.side * 2 < page.y * 1.7)
    }
}
