import Foundation

/// A clue for page review. Compare counts so rearranging a table or
/// changing “+8” to “8” does not look like a reversal. Never edit a value.
struct SignChange: Sendable, Equatable {
    let before: String
    let after: String
    let selection: NSRange?

    private static let number = try! NSRegularExpression(
        pattern: #"(?<![\w.+−-])[+−-]?\d+(?:[.,]\d+)*%?(?![\w%]|[.,]\d|[−-]\d)"#
    )

    @concurrent static func compare(_ original: String, _ reading: String) async throws -> [Self] {
        let old = try values(in: original)
        let new = try values(in: reading)
        var changes: [SignChange] = []
        let negatives = Set(old.keys.filter { $0.hasPrefix("−") })
            .union(new.keys.filter { $0.hasPrefix("−") })
        for minus in negatives {
            try Task.checkCancellation()
            let lost = (old[minus]?.count ?? 0) - (new[minus]?.count ?? 0)
            guard lost != 0 else { continue }
            let amount = String(minus.dropFirst())
            let plus = "+" + amount
            let direction = lost > 0 ? 1 : -1
            let explicit = direction * ((new[plus]?.count ?? 0) - (old[plus]?.count ?? 0))
            let unsigned = direction * ((new[amount]?.count ?? 0) - (old[amount]?.count ?? 0))
            // Unsigned matches are ambiguous if an entire row was added
            // or removed. Require the total occurrences to stay the same.
            guard explicit + unsigned > 0,
                  explicit > 0 || explicit + unsigned == abs(lost) else { continue }
            let other = explicit > 0 ? plus : amount
            let before = lost > 0 ? minus : other
            let after = lost > 0 ? other : minus
            guard let found = new[after] else { continue }
            changes.append(SignChange(before: before, after: after, selection: found.count == 1 ? found.first : nil))
        }
        return changes.sorted { old[$0.before]!.first.location < old[$1.before]!.first.location }
    }

    private struct Occurrences {
        let first: NSRange
        var count = 0
    }

    private static func values(in text: String) throws -> [String: Occurrences] {
        let body = text as NSString
        var values: [String: Occurrences] = [:]
        number.enumerateMatches(in: text, range: NSRange(location: 0, length: body.length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            // Ignore identifiers with implausibly long runs of digits.
            guard let match, match.range.length <= 40 else { return }
            let key = body.substring(with: match.range).replacingOccurrences(of: "-", with: "−")
            values[key, default: Occurrences(first: match.range)].count += 1
        }
        try Task.checkCancellation()
        return values
    }
}
