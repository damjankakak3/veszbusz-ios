import SwiftUI
import VeszBuszShared

enum PanelLevel: Int, CaseIterable { case low, middle, high }

/// A panel over the foot of a page, which the rider can pull up and down.
/// Not a system sheet: that is a page of its own, and closing the one under it could leave the sheet
/// standing over the rest of the app, where nothing closed it any more.
struct PullUpPanel<Content: View>: View {
    @Binding var level: PanelLevel
    @ViewBuilder let content: Content
    @State private var pulled = Pulled()

    var body: some View {
        // Nothing in here may read `pulled`: under a moving finger only the frame is laid out anew, not what stands in it.
        GeometryReader { space in
            let foot = space.safeAreaInsets.bottom, heights = heights(space.size.height + foot, foot)
            let gap = floats && level != .high ? 8.0 : 0
            PanelFrame(level: level, heights: heights, pulled: pulled, move: { move(to: $0) }, letGo: { letGo(heights, $0, $1) }) {
                content
                    .environment(\.panelPull, PanelPull(level: level, moved: { pulled.down = $0 }, ended: { letGo(heights, $0, $1) }))
                    // Always as tall as the panel gets. What hangs out at the foot of a lower one is room to scroll into.
                    .safeAreaPadding(.bottom, heights[2] - heights[level.rawValue] + max(foot, gap))
                    // And as wide as where it is at rest: with another width at each step every line of text is measured anew.
                    .frame(width: max(0, space.size.width - 2 * gap), height: heights[2])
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
    let pulled: Pulled
    let move: (PanelLevel) -> Void
    let letGo: (_ moved: Double, _ speed: Double) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        let height = min(max(heights[level.rawValue] - pulled.down, heights[0]), heights[2])
        // From the middle up it grows out to the edges and lets nothing through.
        let rise = max(0, (height - heights[1]) / max(1, heights[2] - heights[1]))
        let gap = floats ? 8 * (1 - rise) : 0
        // An overlay, which has no say in the size: pulled all the way up the panel is taller than the
        // safe area, and would be lined up with its top instead of the foot of the screen.
        Color.clear.allowsHitTesting(false).overlay(alignment: .bottom) {
            content
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: height - gap, alignment: .top)
                // The dark map tints the glass so much that small text gets lost on it.
                .background { if scheme == .dark { Color.black.opacity(0.45) } }
                .background(surface.opacity(floats ? rise : 1))
                .clipShape(shape)
                .background { if floats { Color.clear.glass(shape) } else { shape.fill(surface).shadow(color: .black.opacity(0.15), radius: 10) } }
                .overlay(alignment: .top) { grabber }
                .padding([.horizontal, .bottom], gap)
        }
        .background {
            Color.black.opacity(0.25 * rise).ignoresSafeArea()
                .onTapGesture { move(.middle) }
                .allowsHitTesting(level == .high).accessibilityHidden(true)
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
        let top = floats ? 40.0 : 12.0, bottom = floats ? 40.0 : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
    }

    /// What a system sheet stands on. Two plain colours: an animation asks for them on the render thread,
    /// where Swift stops the app over a closure that was written in a view.
    private var surface: Color { scheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.118) : .white }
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
        if let pull {
            // At its ends the panel has nowhere to go: there the finger scrolls, or pulls down to refresh.
            let up = !isScrolled && pull.level != .high, down = !isScrolled && pull.level != .low
            content.contentShape(.rect).gesture(Pull(begins: { $0 < 0 ? up : down }, moved: pull.moved, ended: pull.ended))
        } else {
            content
        }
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
