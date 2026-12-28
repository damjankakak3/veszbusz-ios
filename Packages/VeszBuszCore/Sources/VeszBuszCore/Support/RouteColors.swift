import Foundation

/// Route colours and names as BKK shows them.
public enum RouteColors {
    public static let fallback = "#009EE3"

    /// Fixed by BKK's visual identity; the API gets these wrong now and then.
    private static let known = [
        "M1": "F5A800", "M2": "E21E27", "M3": "0066B3", "M4": "00A650",
        "H5": "7B4F9E", "H6": "7B4F9E", "H7": "7B4F9E", "H8": "7B4F9E", "H9": "7B4F9E",
    ]

    /// Slate, for lines BKK has nothing to do with.
    public static let regional = "#64748B"

    /// "#RRGGBB" for a route, brand colour first.
    public static func hex(_ shortName: String, api: String?) -> String {
        "#" + (known[shortName.uppercased()] ?? api?.removingPrefix("#").nonBlank ?? "009EE3")
    }

    public static func components(_ hex: String) -> (red: Double, green: Double, blue: Double) {
        let digits = hex.removingPrefix("#")
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return components(fallback) }
        return (Double(value >> 16 & 255) / 255, Double(value >> 8 & 255) / 255, Double(value & 255) / 255)
    }

    /// White as on BKK's signs, black where white could not be read (yellow).
    public static func readableText(on hex: String) -> String {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let color = components(hex)
        let luminance = 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
        return 1.05 / (luminance + 0.05) < 2.4 ? "#000000" : "#FFFFFF"
    }

    /// Budapest night routes are numbered 900 to 999, some with a letter: 905A.
    public static func isNight(_ shortName: String) -> Bool { Int(shortName.prefix(while: \.isNumber)).map((900...999).contains) ?? false }
}

/// Metro, HÉV, train, tram, trolley, bus: how riders rank a transfer.
public enum RouteOrder {
    public static func rank(_ type: RouteType, _ shortName: String) -> Int {
        switch type {
        case .metro: 0
        case .rail: shortName.uppercased().hasPrefix("H") ? 1 : 2
        case .tram: 3
        case .trolleybus: 4
        case .bus: 5
        default: 6
        }
    }

    /// "9" before "72M" before "105".
    public static func naturalKey(_ shortName: String) -> String {
        let prefix = shortName.prefix { !$0.isNumber }
        let number = shortName.dropFirst(prefix.count).prefix(while: \.isNumber)
        let rest = shortName.dropFirst(prefix.count + number.count)
        return prefix + String(repeating: "0", count: (5 - number.count).atLeast(0)) + number + rest
    }
}
