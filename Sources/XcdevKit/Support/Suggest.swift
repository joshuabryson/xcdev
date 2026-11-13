public enum Suggest {
    /// Up to `limit` candidates close to `input` (edit distance, or containing it), best first.
    public static func closest(to input: String, in candidates: [String], limit: Int = 3) -> [String] {
        let needle = input.lowercased()
        let threshold = max(2, input.count / 2)
        let scored = candidates.map { ($0, distance(needle, $0.lowercased())) }
        let filtered = scored.filter { $0.1 <= threshold || $0.0.lowercased().contains(needle) }
        let sorted = filtered.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        let prefixed = sorted.prefix(limit)
        return Array(prefixed).map(\.0)
    }

    public static func distance(_ lhs: String, _ rhs: String) -> Int {
        let lhs = Array(lhs), rhs = Array(rhs)
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }
        var previous = Array(0...rhs.count)
        for row in 1...lhs.count {
            var current = [row] + Array(repeating: 0, count: rhs.count)
            for column in 1...rhs.count {
                let cost = lhs[row - 1] == rhs[column - 1] ? 0 : 1
                current[column] = min(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + cost)
            }
            previous = current
        }
        return previous[rhs.count]
    }
}
