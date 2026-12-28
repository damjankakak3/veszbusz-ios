import SwiftUI
import VeszBuszCore

extension Color {
    public init(hex: String) {
        let parts = RouteColors.components(hex)
        self.init(.sRGB, red: parts.red, green: parts.green, blue: parts.blue)
    }

    init(light: String, dark: String) {
        self.init(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light)) })
    }

    /// The app's green, bright enough to read on black in the dark.
    public static let brand = Color(light: "#01624B", dark: "#5FD0B0")
    /// The icon's green in both appearances, for filled shapes under white text.
    public static let brandFill = Color(light: "#01624B", dark: "#0B7A5F")
}

extension ArrivalStatus {
    public var color: Color {
        switch self {
        case .onTime: Color(light: "#1B6D2F", dark: "#8BD892")
        case .early: Color(light: "#7A4A9E", dark: "#E3B5FF")
        case .slightDelay: Color(light: "#7A5900", dark: "#F2C14A")
        case .delayed: Color(light: "#B3261E", dark: "#FFB4A9")
        case .unknown: .secondary
        }
    }
}

/// A line's colour made readable as text or a thin stroke on the background.
public struct RouteTint: ShapeStyle {
    let hex: String

    public init(_ hex: String) { self.hex = hex }

    public func resolve(in environment: EnvironmentValues) -> some ShapeStyle { Self.color(hex, environment.colorScheme) }

    /// The same for what only takes a colour, such as a line on the map.
    public static func color(_ hex: String, _ scheme: ColorScheme) -> Color {
        let color = Color(hex: hex), light = luminance(hex)
        // Night lines are black: halfway to white they would still read as faded.
        if scheme == .dark { return light < 0.35 ? color.mix(with: .white, by: light < 0.05 ? 0.8 : 0.45) : color }
        return light > 0.6 ? color.mix(with: .black, by: 0.45) : color
    }

    static func luminance(_ hex: String) -> Double {
        let parts = RouteColors.components(hex)
        return 0.2126 * parts.red + 0.7152 * parts.green + 0.0722 * parts.blue
    }
}
