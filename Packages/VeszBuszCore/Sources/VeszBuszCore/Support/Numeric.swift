import Foundation

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }

    func atLeast(_ lower: Self) -> Self { max(self, lower) }

    func atMost(_ upper: Self) -> Self { min(self, upper) }
}

extension Double {
    /// Nearest whole number, halves rounded up.
    /// Halves go up.
    var roundedInt: Int { Int((self + 0.5).rounded(.down)) }

    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var isBlank: Bool { trimmed.isEmpty }

    /// The string itself, or nil when it holds nothing but whitespace.
    var nonBlank: String? { isBlank ? nil : self }

    func ifBlank(_ fallback: @autoclosure () -> String) -> String { isBlank ? fallback() : self }

    func equalsIgnoringCase(_ other: String) -> Bool { lowercased() == other.lowercased() }

    /// The part before the first `separator`; the whole string when it is missing.
    func before(_ separator: String) -> String {
        range(of: separator).map { String(self[..<$0.lowerBound]) } ?? self
    }

    /// The part after the first `separator`; `fallback` when it is missing.
    func after(_ separator: String, else fallback: String) -> String {
        range(of: separator).map { String(self[$0.upperBound...]) } ?? fallback
    }

    /// The part after the last `separator`; `fallback` when it is missing.
    func afterLast(_ separator: String, else fallback: String) -> String {
        range(of: separator, options: .backwards).map { String(self[$0.upperBound...]) } ?? fallback
    }

    func removingPrefix(_ prefix: String) -> String {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }

    /// Lowercase without accents ("Kőbánya" becomes "kobanya").
    var folded: String {
        let lower = lowercased()
        if lower.utf8.allSatisfy({ $0 < 128 }) { return lower }
        var out = String.UnicodeScalarView()
        for scalar in lower.decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark {
            out.append(scalar)
        }
        return String(out)
    }

    /// Everything outside a-z and 0-9 turned into single spaces.
    var asciiWords: [String] {
        split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
    }

    /// The text without "(…)" parts and the space before them.
    var withoutParentheses: String {
        replacingOccurrences(of: "\\s*\\([^)]*\\)", with: "", options: .regularExpression)
    }

    /// Capture groups of the first match, the whole match first.
    func firstMatch(_ pattern: String, ignoringCase: Bool = false) -> [String]? {
        guard let regex = RegexCache.shared.regex(pattern, ignoringCase: ignoringCase),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self))
        else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: self).map { String(self[$0]) } ?? ""
        }
    }

    func matches(_ pattern: String, ignoringCase: Bool = false) -> Bool {
        firstMatch(pattern, ignoringCase: ignoringCase) != nil
    }
}

private final class RegexCache: @unchecked Sendable {
    static let shared = RegexCache()
    private let lock = NSLock()
    private var cache: [String: NSRegularExpression] = [:]

    func regex(_ pattern: String, ignoringCase: Bool) -> NSRegularExpression? {
        let key = (ignoringCase ? "i:" : "c:") + pattern
        return lock.withLock {
            if let known = cache[key] { return known }
            let regex = try? NSRegularExpression(pattern: pattern, options: ignoringCase ? [.caseInsensitive] : [])
            cache[key] = regex
            return regex
        }
    }
}

extension Sequence {
    /// The first element of each key, in the original order.
    func distinct<Key: Hashable>(by key: (Element) -> Key) -> [Element] {
        var seen = Set<Key>()
        return filter { seen.insert(key($0)).inserted }
    }

    /// Stable sort by several keys: `areInOrder` returns nil on a tie.
    func stableSorted(_ compare: (Element, Element) -> Bool?) -> [Element] {
        enumerated().sorted { a, b in
            compare(a.element, b.element) ?? (a.offset < b.offset)
        }.map(\.element)
    }

    func sorted<Value: Comparable>(on value: (Element) -> Value) -> [Element] {
        stableSorted { a, b in
            let x = value(a), y = value(b)
            return x == y ? nil : x < y
        }
    }

    func firstMin<Value: Comparable>(by value: (Element) -> Value) -> Element? {
        var best: (Element, Value)?
        for element in self {
            let v = value(element)
            if best == nil || v < best!.1 { best = (element, v) }
        }
        return best?.0
    }

    func firstMax<Value: Comparable>(by value: (Element) -> Value) -> Element? {
        var best: (Element, Value)?
        for element in self {
            let v = value(element)
            if best == nil || v > best!.1 { best = (element, v) }
        }
        return best?.0
    }
}

extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
    public subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }

    var lastIndex: Int { count - 1 }
}

/// A delay in whole minutes. The same late bus has to be equally late on every page.
public func delayMinutes(seconds: Int) -> Int { (Double(seconds) / 60).roundedInt }
