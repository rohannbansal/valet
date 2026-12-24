import Foundation

/// Finds the day a document runs out in its text, in plain code. A suggestion only: the user confirms it.
public enum DocumentDates {
    private static let words = [
        "expir", "valid until", "valid till", "valid thru", "valid through", "valid upto", "valid up to", "valid to",
        "valid from", "validity", "renew", "end date", "policy period", "period of insurance",
    ]
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// The latest date on a line that speaks of expiry, or on the first line with a date of the two below it (printed
    /// forms put the label above the value). Nil when no such line has one. `dayFirst` reads 03/04/2027 as 3 April.
    public static func expiry(in text: String, dayFirst: Bool) -> DayDate? {
        let lines = text.components(separatedBy: .newlines).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var found: [DayDate] = []
        for (index, line) in lines.enumerated() {
            guard let word = words.compactMap({ line.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { continue }
            let candidates = [String(line[word.lowerBound...])] + lines[(index + 1)...].prefix(2)
            if let dated = candidates.lazy.map({ dates(in: $0, dayFirst: dayFirst) }).first(where: { !$0.isEmpty }),
               let last = dated.max() {
                found.append(last)
            }
        }
        return found.max()
    }

    static func dates(in line: String, dayFirst: Bool) -> [DayDate] {
        let month = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*(?:/[a-z]+)?"
        var found: [DayDate] = []
        func add(_ year: String, _ month: Int?, _ day: String) {
            guard let year = Int(year), (2000...2100).contains(year), let month, let day = Int(day),
                  let date = DayDate(string: String(format: "%04d-%02d-%02d", year, month, day)) else { return }
            found.append(date)
        }
        for m in matches("(?<!\\d)(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})(?!\\d)", line) { add(m[0], Int(m[1]), m[2]) }
        for m in matches("(?<!\\d)(\\d{1,2})\\s?[-/. ]\\s?(\\d{1,2})\\s?[-/. ]\\s?(\\d{4})(?!\\d)", line) {
            guard let a = Int(m[0]), let b = Int(m[1]) else { continue }
            // A number over 12 can only be the day, whichever order the user writes.
            let first = a > 12 ? true : b > 12 ? false : dayFirst
            first ? add(m[2], b, m[0]) : add(m[2], a, m[1])
        }
        for m in matches("(?<!\\d)(\\d{1,2})(?:st|nd|rd|th)?[\\s\\-/.,]*\(month)[\\s\\-/.,]*(\\d{4})(?!\\d)", line) {
            add(m[2], months.firstIndex(of: m[1]).map { $0 + 1 }, m[0])
        }
        for m in matches("\\b\(month)\\.?\\s*(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})(?!\\d)", line) {
            add(m[2], months.firstIndex(of: m[0]).map { $0 + 1 }, m[1])
        }
        return found
    }

    private static func matches(_ pattern: String, _ line: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).map { match in
            (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
        }
    }
}
