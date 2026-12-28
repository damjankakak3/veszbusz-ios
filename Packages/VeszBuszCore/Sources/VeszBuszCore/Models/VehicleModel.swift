import Foundation

/// What a vehicle is, read from FUTÁR's free-text model.
///
/// FUTÁR has no air conditioning flag, so it comes from the model: true only
/// for models known to cool the passenger area. Unknown models stay false, so
/// the app never promises what is not there.
public struct VehicleModel: Hashable, Sendable {
    /// The label as FUTÁR sends it.
    public var label: String
    /// For tight spots: "Citaro C2", "CAF".
    public var shortName: String
    public var airConditioned: Bool
    /// Battery buses only; trams and trolleybuses are electric anyway.
    public var electricBus: Bool

    /// The label as a person would write it: "Volvo 7700A csuklós", not
    /// "VOLVO 7700A típusú csuklós autóbusz (bérelt)".
    public var displayName: String {
        let plain = label.withoutParentheses
            .replacingOccurrences(of: "4. gen. ", with: "")
            .replacingOccurrences(of: "ConectoG", with: "Conecto G")
            .replacingOccurrences(of: "VanHool", with: "Van Hool")
            .replacingOccurrences(of: "csukl.", with: "csuklós")
        let words = plain.split(whereSeparator: \.isWhitespace).map(String.init).filter { !Self.obvious.contains($0) }
        return words.isEmpty ? label : words.map(Self.calm).joined(separator: " ")
    }

    /// Goes without saying next to a route badge; only "csuklós" tells something.
    private static let obvious: Set<String> = ["típusú", "szóló", "autóbusz", "busz", "trolibusz", "tr.", "szerelvény"]

    /// "GANZ-SOLARIS" to "Ganz-Solaris"; short names (MAN, CAF) and type codes stay.
    private static func calm(_ word: String) -> String {
        let parts = word.components(separatedBy: "-")
        let isShouted = word != "ATAK" && parts.allSatisfy { $0.count >= 4 && $0.allSatisfy { $0.isLetter && $0.isUppercase } }
        return isShouted ? parts.map(\.capitalized).joined(separator: "-") : word
    }

    public init(label: String, shortName: String, airConditioned: Bool, electricBus: Bool) {
        self.label = label
        self.shortName = shortName
        self.airConditioned = airConditioned
        self.electricBus = electricBus
    }

    public init?(_ raw: String?) {
        guard let clean = raw?.trimmed.nonBlank else { return nil }
        let text = clean.lowercased()
        let rule = Self.rules.first { rule in rule.parts.allSatisfy(text.contains) }
        self.init(
            label: clean,
            shortName: rule?.name ?? Self.fallbackShortName(clean),
            airConditioned: rule?.airConditioned ?? false,
            electricBus: rule?.electric ?? false
        )
    }

    private static func fallbackShortName(_ label: String) -> String {
        label.before("(").before(" típusú").trimmed
            .split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
    }

    private struct Rule: Sendable {
        let parts: [String]
        let name: String
        let airConditioned: Bool
        let electric: Bool

        init(_ parts: [String], _ name: String, ac: Bool, electric: Bool = false) {
            self.parts = parts
            self.name = name
            self.airConditioned = ac
            self.electric = electric
        }
    }

    // First match wins, specific models before the families that contain their
    // names. Volán coaches are not covered by the public fleet counts.
    private static let rules: [Rule] = [
        // Trams first: "CAF 5 modulos" must not read as a Modulo bus
        Rule(["caf"], "CAF", ac: true),
        Rule(["combino"], "Combino", ac: true),
        Rule(["tátra"], "Tátra", ac: false),
        Rule(["tatra"], "Tátra", ac: false),
        Rule(["kcsv"], "Ganz", ac: false),
        Rule(["fogaskerekű"], "Fogaskerekű", ac: false),
        // Battery buses
        Rule(["byd"], "BYD", ac: true, electric: true),
        Rule(["ecitaro"], "eCitaro", ac: true, electric: true),
        Rule(["ikarus", "120e"], "Ikarus 120e", ac: true, electric: true),
        Rule(["solaris", "urbino", "electric"], "Urbino electric", ac: true, electric: true),
        Rule(["karsan", "e-atak"], "Karsan e-ATAK", ac: true, electric: true),
        Rule(["modulo", "c68e"], "Modulo Medio", ac: true, electric: true),
        // Trolleybuses ("GANZ-SOLARIS" before the Ganz trams)
        Rule(["4. gen", "trollino"], "Trollino", ac: true),
        Rule(["skoda", "trollino"], "Trollino", ac: true),
        Rule(["trollino"], "Trollino", ac: false),
        Rule(["ganz"], "Ganz", ac: false),
        // Buses with passenger air conditioning
        Rule(["citaro", "c2"], "Citaro C2", ac: true),
        Rule(["citaro"], "Citaro", ac: true),
        Rule(["conecto"], "Conecto", ac: true),
        Rule(["lions city 12"], "Lions City", ac: true),
        Rule(["lions city c18"], "Lions City", ac: true),
        Rule(["lions city a21", "arriva"], "Lions City", ac: true),
        Rule(["modulo"], "Modulo", ac: true),
        Rule(["karsan"], "Karsan ATAK", ac: true),
        Rule(["ikarus", "127v"], "Ikarus 127V", ac: true),
        Rule(["volvo", "7900"], "Volvo 7900", ac: true),
        Rule(["volvo", "hibrid"], "Volvo 7900", ac: true),
        Rule(["volvo", "7700a"], "Volvo 7700", ac: true),
        Rule(["vanhool"], "Van Hool", ac: true),
        Rule(["urbino"], "Urbino", ac: true),
        // No air conditioning, or not known
        Rule(["volvo", "7700"], "Volvo 7700", ac: false),
        Rule(["ikarus"], "Ikarus", ac: false),
        // Trains
        Rule(["flirt"], "Flirt", ac: true),
        Rule(["kiss"], "Kiss", ac: true),
        Rule(["mxa"], "MXA", ac: false),
    ]
}
