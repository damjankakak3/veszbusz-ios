import SwiftUI

/// The bus of the app icon, the same drawing as App/Icons/*.icon/Assets/bus.svg
/// and the Android launcher icon. The shape covers the whole icon, margins included.
public struct AppIconBus: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        // The part of the 108 unit Android canvas that the icon shows.
        let seen = CGRect(x: 22, y: 22.5, width: 64, height: 64)
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 34, y: 38, width: 40, height: 32), cornerSize: CGSize(width: 4, height: 4), style: .circular)
        // Windscreen and the two lamps are holes.
        path.addRect(CGRect(x: 40, y: 42, width: 28, height: 12))
        path.addRect(CGRect(x: 40, y: 58, width: 8, height: 6))
        path.addRect(CGRect(x: 60, y: 58, width: 8, height: 6))
        for x in [44.0, 64.0] {
            path.move(to: CGPoint(x: x + 3, y: 70))
            path.addArc(center: CGPoint(x: x, y: 70), radius: 3, startAngle: .zero, endAngle: .degrees(180), clockwise: false)
            path.closeSubpath()
        }
        return path.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY)
                .scaledBy(x: rect.width / seen.width, y: rect.height / seen.height)
                .translatedBy(x: -seen.minX, y: -seen.minY)
        )
    }
}

/// The app icon in one of its colours, as it looks on the home screen.
public struct AppIconArt: View {
    public enum Variant: String, CaseIterable, Sendable {
        case standard, oled, white, blue, sage, purple

        var back: Color {
            switch self {
            case .standard: Color(red: 0.00392, green: 0.38431, blue: 0.29412)
            case .oled: .black
            case .white: .white
            case .blue: Color(red: 0.10196, green: 0.30980, blue: 0.54510)
            case .sage: Color(red: 0.36078, green: 0.48627, blue: 0.36078)
            case .purple: Color(red: 0.36863, green: 0.24706, blue: 0.66667)
            }
        }

        /// The black and the white icon are flat, like their .icon files.
        var top: Color { self == .oled || self == .white ? back : back.mix(with: .white, by: 0.12) }
    }

    private let variant: Variant
    private let size: Double

    public init(_ variant: Variant = .standard, size: Double) {
        self.variant = variant
        self.size = size
    }

    public var body: some View {
        let edge = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
        AppIconBus()
            .fill(variant == .white ? Variant.standard.back : .white, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [variant.top, variant.back], startPoint: .top, endPoint: .bottom), in: edge)
            .overlay { edge.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}
