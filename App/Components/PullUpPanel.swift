import SwiftUI
import VeszBuszShared

enum PanelLevel: Int, CaseIterable { case low, middle, high }

/// A panel over the foot of a page, which the rider can pull up and down.
/// Not a system sheet: that is a page of its own, and closing the one under it could leave the sheet
/// standing over the rest of the app, where nothing closed it any more.
///
/// On a phone lying on its side the same panel stands beside the page. It must not be another one: everything on it
/// would be built anew in the middle of the turn.
struct PullUpPanel<Content: View>: View {
    @Binding var level: PanelLevel
    /// How wide it is beside the page, nil at its foot.
    let side: Double?
    @ViewBuilder let content: Content
    @State private var pulled = Pulled()

    var body: some View {
        // Nothing in here may read `pulled`: under a moving finger only the frame is laid out anew, not what stands in it.
        GeometryReader { space in
            let foot = space.safeAreaInsets.bottom, heights = heights(space.size.height + foot, foot)
            let gap = floats && level != .high && side == nil ? 8.0 : 0, room = space.size.height + foot
            PanelFrame(level: level, heights: heights, side: side, lead: side == nil ? 0 : space.safeAreaInsets.leading, room: room, pulled: pulled, move: { move(to: $0) }, letGo: { letGo(heights, $0, $1) }) {
                content
                    .environment(\.panelPull, side == nil ? PanelPull(level: level, moved: { pulled.down = $0 }, ended: { letGo(heights, $0, $1) }) : nil)
                    // Always as tall as the panel gets. What hangs out at the foot of a lower one is room to scroll into.
                    .safeAreaPadding(.bottom, side == nil ? heights[2] - heights[level.rawValue] + max(foot, gap) : foot)
                    // And as wide as where it is at rest: with another width at each step every line of text is measured anew.
                    .frame(width: side ?? max(0, space.size.width - 2 * gap), height: side == nil ? heights[2] : room)
            }
        }
    }

    private func letGo(_ heights: [Double], _ moved: Double, _ speed: Double) {
        // Where it would come to rest if it were let slide.
        let rest = heights[level.rawValue] - moved - speed * 0.15
        let new = PanelLevel.allCases.min { abs(heights[$0.rawValue] - rest) < abs(heights[$1.rawValue] - rest) } ?? level
        // It goes on as fast as the finger was, which a spring wants to know as a part of the way.
        let way = heights[new.rawValue] - min(max(heights[level.rawValue] - moved, heights[0]), heights[2])
        move(to: new, speed: abs(way) > 1 ? min(max(-speed / way, 0), 6) : 0)
    }

    private func move(to new: PanelLevel, speed: Double = 0) {
        withAnimation(.interpolatingSpring(duration: 0.5, bounce: 0.15, initialVelocity: speed)) {
            level = new
            pulled.down = 0
        }
    }

    /// About those of a system sheet, but the buttons at the top of the page stay free: `room` reaches from the status bar
    /// to the foot of the screen.
    private func heights(_ room: Double, _ foot: Double) -> [Double] {
        let high = room - 60, low = min(250 + foot, high)
        return [low, max(low, room * 0.55), high]
    }
}

/// How far the finger has taken the panel, downwards.
@MainActor @Observable
private final class Pulled {
    var down = 0.0
}

/// From iOS 26 panels are glass and stand clear of the edges.
private let floats = if #available(iOS 26, *) { true } else { false }

/// The panel itself, which is all that changes while it is pulled.
private struct PanelFrame<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let level: PanelLevel
    let heights: [Double]
    let side: Double?
    /// From there to the edge of the screen.
    let lead: Double
    /// From the top of the page to the foot of the screen.
    let room: Double
    let pulled: Pulled
    let move: (PanelLevel) -> Void
    let letGo: (_ moved: Double, _ speed: Double) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        let height = side == nil ? min(max(heights[level.rawValue] - pulled.down, heights[0]), heights[2]) : room
        // From the middle up it grows out to the edges and lets nothing through.
        let rise = side == nil ? max(0, (height - heights[1]) / max(1, heights[2] - heights[1])) : 0
        let gap = floats && side == nil ? 8 * (1 - rise) : 0
        // An overlay, which has no say in the size: pulled all the way up the panel is taller than the
        // safe area, and would be lined up with its top instead of the foot of the screen.
        Color.clear.allowsHitTesting(false).overlay(alignment: side == nil ? .bottom : .bottomLeading) {
            content
                .frame(minWidth: 0, maxWidth: side ?? .infinity)
                .frame(height: height - gap, alignment: .top)
                .padding(.leading, lead)
                // The same grounds beside the page and at its foot: others would stand in the new place at once, and what is written
                // on them would follow without any.
                // The dark map tints the glass so much that small text gets lost on it.
                .background(Color.black.opacity(scheme == .dark ? 0.45 : 0))
                // Never quite gone: one that comes anew in the middle of a turn is in the new place at once.
                .background(surface.opacity(side == nil && floats ? max(0.01, rise) : 1))
                .clipShape(shape)
                .background { if floats { Color.clear.glass(shape) } else { shape.fill(surface).shadow(color: .black.opacity(0.15), radius: 10) } }
                .overlay(alignment: .top) { if side == nil { grabber } }
                .padding([.horizontal, .bottom], gap)
                .padding(.leading, -lead)
        }
        .background {
            Color.black.opacity(0.25 * rise).ignoresSafeArea()
                .onTapGesture { move(.middle) }
                .allowsHitTesting(level == .high && side == nil).accessibilityHidden(true)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var grabber: some View {
        Capsule().fill(.tertiary).frame(width: 56, height: 4)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .frame(height: 26)
            // A finger that aims at the edge also lands a little above it.
            .padding(.top, 16)
            .contentShape(.rect)
            .onTapGesture { move(level == .high ? .middle : PanelLevel(rawValue: level.rawValue + 1) ?? .high) }
            .gesture(Pull { pulled.down = $0 } ended: { letGo($0, $1) })
            .offset(y: -16)
            .accessibilityElement()
            .accessibilityLabel("Panel magassága")
            .accessibilityValue(level == .low ? "alacsony" : level == .middle ? "félig nyitva" : "teljesen nyitva")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(PanelLevel(rawValue: level.rawValue + 1) ?? level)
                case .decrement: move(PanelLevel(rawValue: level.rawValue - 1) ?? level)
                @unknown default: break
                }
            }
    }

    private var shape: UnevenRoundedRectangle {
        let top = side != nil ? 0 : floats ? 40.0 : 12.0, bottom = floats && side == nil ? 40.0 : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
    }

    /// What a system sheet stands on. Two plain colours: an animation asks for them on the render thread,
    /// where Swift stops the app over a closure that was written in a view.
    private var surface: Color { scheme == .light ? .white : side == nil ? Color(red: 0.11, green: 0.11, blue: 0.118) : .black }
}

/// How what stands on a panel moves it.
private struct PanelPull {
    let level: PanelLevel
    let moved: (Double) -> Void
    let ended: (_ moved: Double, _ speed: Double) -> Void
}

private extension EnvironmentValues {
    @Entry var panelPull: PanelPull? = nil
}

extension View {
    /// The panel can be taken here too, not only by its grabber. Once its content has been scrolled the finger means the content.
    func pullsPanel(isScrolled: Bool) -> some View { modifier(PullsPanel(isScrolled: isScrolled)) }
}

private struct PullsPanel: ViewModifier {
    @Environment(\.panelPull) private var pull
    let isScrolled: Bool

    func body(content: Content) -> some View {
        // At its ends the panel has nowhere to go: there the finger scrolls, or pulls down to refresh. Beside the page it never moves.
        // One way for all of them: with an "if" the content would be built anew when the phone is turned.
        let isFree = pull != nil && !isScrolled, up = isFree && pull?.level != .high, down = isFree && pull?.level != .low
        content.contentShape(.rect).gesture(Pull(begins: { $0 < 0 ? up : down }, moved: { pull?.moved($0) }, ended: { pull?.ended($0, $1) }))
    }
}

/// UIKit's own pan, because it can go before the swipe that closes a zoomed page, and always says when it is over.
private struct Pull: UIGestureRecognizerRepresentable {
    /// Whether to go along with a finger of this speed. Nil always does.
    let begins: ((_ speed: Double) -> Bool)?
    let moved: (Double) -> Void
    let ended: (_ moved: Double, _ speed: Double) -> Void

    init(
        begins: ((_ speed: Double) -> Bool)? = nil, moved: @escaping (Double) -> Void,
        ended: @escaping (_ moved: Double, _ speed: Double) -> Void
    ) {
        self.begins = begins
        self.moved = moved
        self.ended = ended
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var begins: ((_ speed: Double) -> Bool)?

        func gestureRecognizerShouldBegin(_ pull: UIGestureRecognizer) -> Bool {
            guard let begins, let speed = (pull as? UIPanGestureRecognizer)?.velocity(in: nil) else { return true }
            return abs(speed.y) > abs(speed.x) && begins(speed.y)
        }

        func gestureRecognizer(_ pull: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.begins = begins
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.begins = begins }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // The pan notices the finger some way late: from there on, or the panel would start with a jump.
        if pan.state == .began { pan.setTranslation(.zero, in: nil) }
        // In the window: the grabber itself moves along.
        let y = pan.translation(in: nil).y
        switch pan.state {
        case .began, .changed: moved(y)
        case .ended: ended(y, pan.velocity(in: nil).y)
        case .cancelled, .failed: ended(y, 0)
        default: break
        }
    }
}
