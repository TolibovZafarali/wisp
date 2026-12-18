import Foundation

struct DocumentDates {
    let issue: Date?
    let expiration: Date?
    let confirmExpiration: Bool
    let year: Int?
    let uncertain: Bool

    private static let issueLabel = #"(?i)\b(?:date of issue|issue(?:d)?(?: on| date)?|iss\.?|pay date|payment date|statement date|bill date|effective date|date issued|дата выдачи|выдан|berilgan sana)\b"#
    private static let expirationLabel = #"(?i)\b(?:expires?(?: on)?|exp\.?|expiry(?: date)?|expiration(?: date)?|date of expira(?:tion|y)|date of expiry|valid (?:thru|through|until|to)|действител(?:ен|ьна) до|срок действия до|amal qilish muddati)\b"#
    private static let datePattern = #"(?i)\b(?:\d{4}[-./]\d{1,2}[-./]\d{1,2}|\d{1,2}[-./]\d{1,2}[-./]\d{4}|\d{1,2}[ -]+\p{L}{3,10}[,. -]+\d{4}|\p{L}{3,10}\.?[ -]+\d{1,2}[, -]+\d{4})\b"#

    init(text: String, fields: ExtractedFields?) {
        let issued = Self.dates(in: text, label: Self.issueLabel, suggestion: fields?.issueDate)
        let expires = Self.dates(in: text, label: Self.expirationLabel, suggestion: fields?.expiration)
        issue = issued.date
        expiration = expires.date
        confirmExpiration = expires.uncertain || (issued.date.map { start in expires.date.map { $0 < start } ?? false } ?? false)
        let yearLabel = #"(?i)\b(?:(?:tax|registration|filing|calendar|reporting|lease|policy) year|form w-?2|w-?2|tax return|form 1040|1040|registration|apartment lease|year)\b[\s:()–-]{1,6}((?:19|20)\d{2})\b"#
        let beforeLabel = #"(?i)\b((?:19|20)\d{2})\s+(?:form\s+)?(?:w-?2|tax return|1040|registration|apartment lease)\b"#
        let explicit = Self.captures(yearLabel, text) + Self.captures(beforeLabel, text)
        let years = Set(explicit.compactMap(Int.init))
        if years.count == 1 { year = years.first }
        else if years.isEmpty, let issue { year = Calendar(identifier: .gregorian).component(.year, from: issue) }
        else { year = nil }
        uncertain = confirmExpiration || issued.uncertain || years.count > 1
    }

    private static func dates(in text: String, label: String, suggestion: String?) -> (date: Date?, uncertain: Bool) {
        let pattern = label + #"[\s:.,–-]{0,12}("# + datePattern + ")"
        let values = captures(pattern, text)
        let parsed = values.compactMap(parse)
        let distinct = Set(parsed.map(\.date))
        // An unreadable or short-form expiration can coexist with a valid one.
        // Do not silently schedule the readable date and ignore the ambiguity.
        let missingExpiration = label == expirationLabel && captures("(" + label + ")", text).count > values.count
        if distinct.isEmpty {
            // A model suggestion alone never establishes an expiration or triggers a reminder.
            let mentioned = suggestion.map { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) } ?? false
            return (nil, mentioned || missingExpiration || !values.isEmpty)
        }
        guard distinct.count == 1 else { return (nil, true) }
        return (distinct.first, missingExpiration || parsed.contains(where: \.ambiguous) || parsed.count != values.count)
    }

    private static func captures(_ pattern: String, _ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)).compactMap {
            guard $0.range(at: 1).location != NSNotFound else { return nil }
            return nsText.substring(with: $0.range(at: 1))
        }
    }

    private static let months = [
        ["january", "jan", "января", "янв", "yanvar"], ["february", "feb", "февраля", "фев", "fevral"],
        ["march", "mar", "марта", "мар", "mart"], ["april", "apr", "апреля", "апр", "aprel"],
        ["may", "мая", "май", "may"], ["june", "jun", "июня", "июн", "iyun"],
        ["july", "jul", "июля", "июл", "iyul"], ["august", "aug", "августа", "авг", "avgust"],
        ["september", "sep", "sept", "сентября", "сен", "sentabr"], ["october", "oct", "октября", "окт", "oktabr"],
        ["november", "nov", "ноября", "ноя", "noyabr"], ["december", "dec", "декабря", "дек", "dekabr"]
    ]

    private static func parse(_ text: String) -> (date: Date, ambiguous: Bool)? {
        let parts = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard parts.count == 3 else { return nil }
        let year: Int?
        let month: Int?
        let day: Int?
        var ambiguous = false
        if parts.first?.count == 4, Int(parts[0]) != nil {
            year = Int(parts[0]); month = Int(parts[1]); day = Int(parts[2])
        } else if let index = months.firstIndex(where: { $0.contains(parts[0]) }) {
            year = Int(parts[2]); month = index + 1; day = Int(parts[1])
        } else if let index = months.firstIndex(where: { $0.contains(parts[1]) }) {
            year = Int(parts[2]); month = index + 1; day = Int(parts[0])
        } else if let a = Int(parts[0]), let b = Int(parts[1]) {
            year = Int(parts[2])
            month = a > 12 ? b : a
            day = a > 12 ? a : b
            ambiguous = a <= 12 && b <= 12 && a != b
        } else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        guard let year, let month, let day, (1900...2199).contains(year) else { return nil }
        let components = DateComponents(calendar: calendar, year: year, month: month, day: day, hour: 12)
        guard components.isValidDate, let result = calendar.date(from: components) else { return nil }
        return (result, ambiguous)
    }
}
