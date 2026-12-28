import Foundation

/// Long-distance service, or a numbered Budapest suburban line (S70, G43, Z50).
public enum TrainGroup: Int, Sendable, Hashable, CaseIterable {
    case longDistance, suburban

    public var name: String { self == .suburban ? "Elővárosi" : "Távolsági" }
}

/// What FUTÁR knows about MÁV trains. HÉV is a separate network and Volán runs
/// coaches, so neither is a train here.
public enum TrainCatalog {
    public static let mavAgencyId = "BKK_MAV"

    /// Train routes listed in 2026-10. Later ones are found by `discoveryQueries`.
    public static let knownRouteIds = [
        "IC", "IR", "Ex", "EC", "EN", "rjx", "Sz", "S",
        "S10", "S12", "S21", "S30", "S36", "S40", "S42", "S50", "S60", "S70", "S71", "S72", "S76", "S80",
        "G10", "G40", "G43", "G44", "G50", "G60", "G70", "G71", "G80",
        "Z30", "Z50", "Z60", "Z72",
    ].map { "BKK_\($0)" }

    /// Route searches that return every numbered suburban line.
    public static let discoveryQueries = ["S", "G", "Z"]

    private static let suburbanLine = "^[SGZ]\\d+[A-Z]?$"

    public static func group(_ shortName: String) -> TrainGroup {
        shortName.trimmed.matches(suburbanLine, ignoringCase: true) ? .suburban : .longDistance
    }

    /// "InterCity" for IC.
    public static func categoryName(_ shortName: String) -> String {
        let code = shortName.trimmed
        switch code.lowercased() {
        case "ic": return "InterCity"
        case "ir": return "InterRégió"
        case "ex": return "Expresszvonat"
        case "ec": return "EuroCity"
        case "en": return "EuroNight"
        case "rjx", "rj": return "Railjet"
        case "sz": return "Személyvonat"
        case "s": return "Sebesvonat"
        default: break
        }
        guard group(code) == .suburban else { return "Vonat" }
        switch code.uppercased().first {
        case "G": return "Gyorsított elővárosi vonat"
        case "Z": return "Zónázó elővárosi vonat"
        default: return "Elővárosi személyvonat"
        }
    }

    /// Words that mean "a train" without naming one; they never narrow the list.
    private static let genericWords = ["vonat", "vonatok", "vonaton", "mav", "train", "trains", "vasut", "vasutak"]
    private static let categoryWords = [
        "intercity", "interregio", "expresszvonat", "eurocity", "euronight", "railjet",
        "szemelyvonat", "sebesvonat", "elovarosi", "gyorsitott", "zonazo", "tavolsagi",
        "passenger",
    ]

    /// "201 AGRAM - TÓPART InterCity" becomes "AGRAM - TÓPART"; nil when only
    /// the number and category words are left.
    public static func properName(_ tripShortName: String?) -> String? {
        let ignored = Set(categoryWords + genericWords + ["gyorsvonat"])
        let kept = TrainNumbers.nameWithoutNumber(tripShortName)
            .split(separator: " ").map(String.init)
            .filter { !ignored.contains($0.folded) }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        return kept.contains(where: \.isLetter) ? kept : nil
    }

    public static func isGenericWord(_ token: String) -> Bool {
        let folded = token.folded
        return folded == "mav" || (folded.count >= 4 && genericWords.contains { $0.hasPrefix(folded) })
    }

    private static func isCategoryWord(_ folded: String) -> Bool {
        folded.count >= 4 && categoryWords.contains { $0.hasPrefix(folded) }
    }

    /// Whether a route search is really about trains ("vonat", "zónázó").
    public static func isTrainQuery(_ query: String) -> Bool {
        searchTokens(query, keepGeneric: true).contains { isGenericWord($0) || isCategoryWord($0) }
    }

    /// What can only be a place once train words, categories and line codes are
    /// removed; nil when nothing is left.
    public static func placeQuery(_ query: String, knownShortNames: some Sequence<String>) -> String? {
        let codes = Set(knownShortNames.map(\.folded))
        let place = searchTokens(query)
            .filter { $0.count > 2 && !codes.contains($0) && !isCategoryWord($0) }
            .joined(separator: " ")
        return place.count >= 3 ? place : nil
    }

    /// Accent-free search words; generic train words are dropped by default.
    public static func searchTokens(_ query: String, keepGeneric: Bool = false) -> [String] {
        query.folded.asciiWords.filter { keepGeneric || !isGenericWord($0) }
    }
}
