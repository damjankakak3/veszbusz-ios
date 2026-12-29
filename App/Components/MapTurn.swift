import MapKit
import SwiftUI

/// Where the map of a ride stands. Turning the phone turns the page, but not the map: it stays as it lies in the hand,
/// and then swings round by itself.
///
/// The map is larger than the page, so that it can come round as one piece, and it always has the same size and the same margins
/// while it does. Given another size, MapKit draws it anew: it stands still for a moment and is blurred for half a second.
/// So nothing is laid out here but one view with a finished picture in it, which the system can turn without the app.
struct MapStage<Content: View>: UIViewControllerRepresentable {
    /// Of the map.
    let size: CGSize
    /// Where the middle of the map belongs on the page.
    let center: CGPoint
    /// Or else it just goes along with the page.
    let swings: Bool
    /// The page begins to turn. Until the end the map must be left as it is.
    let begin: () -> Void
    /// The page is at rest and the map comes round. Meanwhile it goes where this says.
    let swing: () -> MapCamera?
    let end: (MapCamera?) -> Void
    @ViewBuilder let content: Content

    func makeUIViewController(context: Context) -> Controller { Controller(self) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.update(self, context.transaction) }

    final class Controller: UIViewController {
        private var stage: MapStage
        private let host: UIHostingController<Content>
        /// From the start of a turn until the map stands upright again.
        private var isTurning = false
        private var turns = 0
        private var round: UIViewPropertyAnimator?
        private var glide: Glide?
        /// Apple's name and the link beside it. MapKit measures them by the screen, and on a map that lies askew they grow with every frame.
        private var labels: [(view: UIView, size: CGSize, alpha: CGFloat)] = []
        /// What blurs the map under the clock. While the page turns MapKit takes the whole map for that strip,
        /// and as it may put it there at any time, it is looked for with every frame.
        private var blurs: [UIView] = []
        private var watch: CADisplayLink?

        init(_ stage: MapStage) {
            self.stage = stage
            host = UIHostingController(rootView: stage.content)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.clipsToBounds = true
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            // Its size is its own, whatever becomes of the page.
            host.view.autoresizingMask = []
            addChild(host)
            view.addSubview(host.view)
            host.didMove(toParent: self)
            rest()
        }

        override func size(forChildContentContainer container: any UIContentContainer, withParentContainerSize size: CGSize) -> CGSize { stage.size }

        func update(_ new: MapStage, _ transaction: Transaction) {
            let isElsewhere = new.size != stage.size || new.center != stage.center
            stage = new
            withTransaction(transaction) { host.rootView = new.content }
            if isElsewhere, !isTurning { rest() }
        }

        private func rest() { lay(at: stage.center, angle: 0, size: stage.size) }

        private func lay(at center: CGPoint, angle: Double, size: CGSize? = nil) {
            host.view.transform = CGAffineTransform(rotationAngle: angle)
            if let size, host.view.bounds.size != size { host.view.bounds.size = size }
            host.view.center = center
        }

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            turns += 1
            let turn = turns, way = coordinator.targetTransform, angle = atan2(way.b, way.a)
            // It may still be on its way round, so what counts is what is to be seen.
            let seen = host.view.layer.presentation() ?? host.view.layer, at = seen.position, lies = seen.affineTransform()
            if isTurning {
                round?.stopAnimation(true)
                glide?.stop()
                (round, glide) = (nil, nil)
                host.view.layer.removeAllAnimations()
                lay(at: at, angle: atan2(lies.b, lies.a))
            }
            // Turned right over, the page does not tell when it is at rest. Then the map just goes along.
            guard stage.swings, coordinator.isAnimated, abs(abs(angle) - .pi / 2) < 0.1 else {
                if isTurning { swing() }
                return
            }
            if !isTurning {
                isTurning = true
                stage.begin()
            }
            hideLabels()
            // On the turned page it has to lie the other way to stay where it is.
            let old = CGPoint(x: view.bounds.midX, y: view.bounds.midY), off = CGPoint(x: at.x - old.x, y: at.y - old.y).applying(CGAffineTransform(rotationAngle: -angle))
            coordinator.animate { _ in
                self.lay(at: CGPoint(x: old.y + off.x, y: old.x + off.y), angle: atan2(lies.b, lies.a) - angle)
            } completion: { [weak self] _ in
                if let self, turn == self.turns { self.swing() }
            }
        }

        private func swing() {
            let goal = stage.swing(), curve = MapSwing.curve
            let round = UIViewPropertyAnimator(duration: MapSwing.time, controlPoint1: curve.0, controlPoint2: curve.1) { self.lay(at: self.stage.center, angle: 0) }
            round.addCompletion { [weak self] _ in self?.end(goal) }
            round.startAnimation()
            self.round = round
            guard let map = host.view.firstMap else { return }
            glide = Glide(map, to: goal) { [weak self] in self?.labels.forEach { $0.view.alpha = 0 } }
        }

        private func end(_ goal: MapCamera?) {
            glide?.stop()
            (round, glide, isTurning) = (nil, nil, false)
            rest()
            stage.end(goal)
            showLabels()
        }

        private func hideLabels() {
            guard let map = host.view.firstMap else { return }
            for view in map.subviews where view.bounds.width < map.bounds.width / 2 && !labels.contains(where: { $0.view === view }) {
                labels.append((view, view.bounds.size, view.alpha))
            }
            for label in labels { label.view.alpha = 0 }
            hideBlurs()
            guard watch == nil else { return }
            watch = CADisplayLink(target: self, selector: #selector(hideBlurs))
            watch?.add(to: .main, forMode: .common)
        }

        @objc private func hideBlurs() {
            // The page was closed in the middle of it.
            guard view.window != nil else {
                watch?.invalidate()
                return watch = nil
            }
            for blur in host.view.firstMap?.edgeBlurs ?? [] where !blur.isHidden {
                blur.isHidden = true
                if !blurs.contains(blur) { blurs.append(blur) }
            }
        }

        private func showLabels() {
            let turn = turns
            Task {
                // Once the map has its new margins, which is where they stand.
                try? await Task.sleep(for: .seconds(0.1))
                guard turn == turns, let map = host.view.firstMap else { return }
                for label in labels { label.view.bounds.size = label.size }
                map.setNeedsLayout()
                map.layoutIfNeeded()
                UIView.animate(withDuration: 0.25) { [labels] in for label in labels { label.view.alpha = label.alpha } }
                watch?.invalidate()
                watch = nil
                for blur in blurs { blur.isHidden = false }
                (labels, blurs) = ([], [])
            }
        }
    }
}

private enum MapSwing {
    static let time = 1.2, curve = (CGPoint(x: 0.4, y: 0), CGPoint(x: 0.2, y: 1))
    static let part = UnitCurve.bezier(startControlPoint: UnitPoint(x: curve.0.x, y: curve.0.y), endControlPoint: UnitPoint(x: curve.1.x, y: curve.1.y))
}

/// Takes the camera there in step with the swing. MapKit's own way takes two seconds, whatever it is told.
@MainActor
private final class Glide: NSObject {
    private let map: MKMapView, from: MKMapCamera, to: MapCamera?, step: () -> Void
    private let start = CACurrentMediaTime()
    private var link: CADisplayLink?

    init(_ map: MKMapView, to: MapCamera?, step: @escaping () -> Void) {
        (self.map, self.from, self.to, self.step) = (map, map.camera, to, step)
        super.init()
        link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        // In step with the page, which moves as often as the screen can.
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link?.add(to: .main, forMode: .common)
    }

    func stop() { link?.invalidate() }

    @objc private func frame(_ link: CADisplayLink) {
        step()
        let time = (link.targetTimestamp - start) / MapSwing.time
        guard let to, time < 1 else { return }
        let part = MapSwing.part.value(at: max(0, time)), a = MKMapPoint(from.centerCoordinate), b = MKMapPoint(to.centerCoordinate)
        let turn = (to.heading - from.heading + 540).truncatingRemainder(dividingBy: 360) - 180
        map.camera = MKMapCamera(
            lookingAtCenter: MKMapPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part).coordinate,
            fromDistance: from.centerCoordinateDistance * pow(to.distance / from.centerCoordinateDistance, part),
            pitch: from.pitch + (to.pitch - from.pitch) * part, heading: (from.heading + turn * part + 360).truncatingRemainder(dividingBy: 360)
        )
    }
}

private extension UIView {
    var firstMap: MKMapView? {
        if let map = self as? MKMapView { return map }
        for view in subviews { if let map = view.firstMap { return map } }
        return nil
    }

    /// Three steps down, which leaves out the stops on the map.
    var edgeBlurs: [UIView] {
        subviews.flatMap(\.subviews).flatMap(\.subviews).filter { EdgeBlur.isOne(type(of: $0)) }
    }
}

/// Known by its name only, and a name takes long to get.
@MainActor
private enum EdgeBlur {
    private static var known: [ObjectIdentifier: Bool] = [:]

    static func isOne(_ kind: AnyClass) -> Bool {
        if let known = known[ObjectIdentifier(kind)] { return known }
        let isOne = String(describing: kind).contains("ScrollEdgeEffect")
        known[ObjectIdentifier(kind)] = isOne
        return isOne
    }
}
