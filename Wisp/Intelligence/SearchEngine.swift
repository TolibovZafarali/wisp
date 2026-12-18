import Foundation

/// Search uses only the caller's unlocked records. There is no second database, Spotlight
/// integration or process-wide cache of document text to clear when the vault locks.
enum SearchEngine {
    private typealias Match = (id: UUID, score: Int, date: Date, position: Int)

    @concurrent
    static func search(
        _ query: String, in records: [SearchRecord], family: [String] = [],
        useModel: Bool = false, now: Date = .now
    ) async -> [UUID] {
        let request = Query(query, family: family, records: records, now: now)
        if request.isEmpty { return records.map(\.id) }
        let focus: Set<String>
        if useModel && request.terms.count >= 3 && records.count > 1 && query.split(separator: " ").count >= 4 {
            let subjects = await LocalReader.searchFocus(query)
            // The model may prioritize words from the original query. It cannot add terms,
            // drop constraints, change dates, supply identifiers or manufacture matches.
            focus = Set(subjects.flatMap { TextMatch.words($0) }).intersection(request.terms)
        } else { focus = [] }

        guard !Task.isCancelled else { return [] }
        // Each child reads a range of the same immutable array. Child tasks end with the
        // query, including when a subsequent keystroke cancels the surrounding task.
        let workers = min(4, ProcessInfo.processInfo.activeProcessorCount, records.count / 512)
        var results: [Match]
        if workers <= 1 {
            results = request.matches(in: records, range: records.indices, focus: focus)
        } else {
            results = await withTaskGroup(of: [Match].self) { group in
                for part in 0..<workers {
                    let lower = records.count * part / workers
                    let upper = records.count * (part + 1) / workers
                    group.addTask {
                        request.matches(in: records, range: lower..<upper, focus: focus)
                    }
                }
                var combined = [Match]()
                for await batch in group { combined += batch }
                return combined
            }
        }
        guard !Task.isCancelled else { return [] }
        results.sort { a, b in
            if request.limit != nil && a.date != b.date { return a.date > b.date }
            if a.score != b.score { return a.score > b.score }
            return a.position < b.position
        }
        return results.prefix(request.limit ?? results.count).map(\.id)
    }

    static func suggestions(_ query: String, in records: [SearchRecord]) -> [String] {
        let request = Query(query, family: [], records: records, now: .now)
        guard let term = request.terms.last, term.count >= 2 else { return [] }
        let pairs = TextMatch.pairs(term)
        var seen = Set<String>()
        var matches: [String: (label: String, score: Int)] = [:]
        for record in records where request.accepts(record) {
            if Task.isCancelled { return [] }
            let meta = record.metadata
            let values = [record.title, meta.type, meta.owner, meta.organization, meta.vehicle, meta.authority]
                + meta.tags + meta.keywords + record.folder.components(separatedBy: " / ")
            for value in values where !value.isEmpty {
                let folded = TextMatch.fold(value)
                guard seen.insert(folded).inserted else { continue }
                var score = TextMatch.quality(term, value: folded) * 2
                if score == 0 && !pairs.isEmpty {
                    // Offer looser spelling hints only for real labels. Never use this
                    // proximity threshold for a result or any filing decision.
                    for word in folded.split(separator: " ") where abs(word.count - term.count) <= 2 {
                        let other = TextMatch.pairs(String(word))
                        let common = pairs.intersection(other).count
                        if common >= 3 && 4 * common >= pairs.count + other.count { score = 1; break }
                    }
                }
                if score > 0 && folded != term { matches[folded] = (value, score) }
            }
            if matches.count >= 20 { break }
        }
        return matches.values.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }.prefix(5).map(\.label)
    }

    private struct Query: Sendable {
        var terms: [String]
        let phrase: String
        let needsDates: Bool
        var owner: String?
        var limit: Int?
        var favorites = false
        var expiration: Expiration?
        let today: Date
        let calendar = Calendar(identifier: .gregorian)

        var isEmpty: Bool { terms.isEmpty && limit == nil && !favorites && expiration == nil && owner == nil }

        enum Expiration {
            case expired, future, thisYear, nextYear, month, nextMonth
        }

        init(_ raw: String, family: [String], records: [SearchRecord], now: Date) {
            today = calendar.startOfDay(for: now)
            let input = String(raw.prefix(512))
            var words = TextMatch.words(input)
            let possessive = TextMatch.fold(input).replacingOccurrences(of: "’", with: "'")
            let relatives = ["mother", "father", "mom", "dad", "wife", "husband", "son", "daughter"]
            if possessive.contains("'s") {
                let labels = Set(records.lazy.map { TextMatch.name($0.metadata.owner) }.filter { !$0.isEmpty })
                let names = Set((family + relatives).map(TextMatch.name)).union(labels)
                let phrase = " " + possessive + " "
                // Only names present in the query can match. Avoid compiling a regular
                // expression for every distinct owner in a large unlocked library.
                let candidates = names.filter { !$0.isEmpty && phrase.contains($0 + "'s") }
                for name in candidates.sorted(by: { $0.count > $1.count }) {
                    let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: name) + #"'s\b"#
                    if phrase.range(of: pattern, options: .regularExpression) != nil {
                        // A short profile can identify a longer name only if it is unique.
                        let fullNames = labels.filter { (" " + $0 + " ").contains(" " + name + " ") }
                        owner = fullNames.count == 1 ? fullNames.first : name
                        let profile = Set(TextMatch.words(name))
                        words.removeAll { profile.contains($0) }
                        break
                    }
                }
            }
            let counts = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
                          "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]
            if let index = words.firstIndex(where: { ["last", "latest", "newest", "recent"].contains($0) }) {
                if words.indices.contains(index + 1), ["year", "month"].contains(words[index + 1]) {
                    let unit: Calendar.Component = words[index + 1] == "year" ? .year : .month
                    if let date = calendar.date(byAdding: unit, value: -1, to: now) {
                        words.replaceSubrange(index...index + 1, with: [unit == .year
                            ? String(calendar.component(.year, from: date)) : Self.month(date)])
                    }
                } else {
                    words.remove(at: index)
                    limit = 1
                    if words.indices.contains(index), let count = counts[words[index]] ?? Int(words[index]),
                       (1...1000).contains(count) {
                        limit = count
                        words.remove(at: index)
                    }
                }
            }
            favorites = words.contains(where: { ["favorites", "favorite", "starred", "favourites"].contains($0) })
            if words.contains("expired") { expiration = .expired }
            else if words.contains(where: { ["expire", "expires", "expiration", "expiring"].contains($0) }) {
                if words.contains("year") { expiration = words.contains("next") ? .nextYear : .thisYear }
                else if words.contains("month") { expiration = words.contains("next") ? .nextMonth : .month }
                else { expiration = .future }
            }
            if expiration != nil {
                words.removeAll { ["expire", "expires", "expiration", "expiring", "expired", "year", "month", "this", "next"].contains($0) }
            }
            let ignored: Set<String> = [
                "show", "find", "my", "me", "all", "documents", "document", "files", "file",
                "everything", "related", "to", "for", "from", "the", "a", "an", "with", "of", "in",
                "get", "please", "any", "search", "look", "up", "most", "can", "you", "that", "are",
                "favorites", "favorite", "starred", "favourites"
            ]
            terms = words.filter { !ignored.contains($0) }
            if terms.isEmpty && owner == nil && limit == nil && !favorites && expiration == nil {
                terms = words
            }
            phrase = terms.joined(separator: " ")
            // Dates contribute digits and month names only. Include fuzzy month matches.
            let months = Self.months.joined(separator: " ")
            needsDates = terms.contains { $0.allSatisfy(\.isNumber) || TextMatch.quality($0, value: months) > 0 }
        }

        func matches(in records: [SearchRecord], range: Range<Int>, focus: Set<String>) -> [Match] {
            var results: [Match] = []
            for index in range {
                if Task.isCancelled { return [] }
                let record = records[index]
                guard accepts(record), let score = autoreleasepool(invoking: { score(record, focus: focus) }) else {
                    continue
                }
                results.append((record.id, score, record.metadata.issueDate ?? record.added, index))
            }
            return results
        }

        func accepts(_ record: SearchRecord) -> Bool {
            if favorites && !record.favorite { return false }
            if let owner {
                let label = TextMatch.name(record.metadata.owner)
                let alternatives: Set<String>
                switch owner {
                case "father", "dad": alternatives = ["father", "dad"]
                case "mother", "mom": alternatives = ["mother", "mom"]
                default: alternatives = [owner]
                }
                guard alternatives.contains(label) else { return false }
            }
            guard let expiration else { return true }
            guard let date = record.metadata.expirationDate, !record.metadata.expirationNeedsConfirmation else {
                return false
            }
            switch expiration {
            case .expired: return date < today
            case .future: return date >= today
            case .thisYear: return date >= today && calendar.isDate(date, equalTo: today, toGranularity: .year)
            case .nextYear: return calendar.component(.year, from: date) == calendar.component(.year, from: today) + 1
            case .month: return date >= today && calendar.isDate(date, equalTo: today, toGranularity: .month)
            case .nextMonth:
                guard let next = calendar.date(byAdding: .month, value: 1, to: today) else { return false }
                return calendar.isDate(date, equalTo: next, toGranularity: .month)
            }
        }

        private static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                                     "september", "october", "november", "december"]

        private static func month(_ date: Date) -> String {
            months[Calendar(identifier: .gregorian).component(.month, from: date) - 1]
        }

        private func dateText(_ record: SearchRecord) -> String {
            guard needsDates else { return "" }
            var parts = [record.metadata.year.map(String.init) ?? ""]
            for date in [record.added, record.metadata.issueDate, record.metadata.expirationDate].compactMap({ $0 }) {
                let partsOfDate = calendar.dateComponents([.day, .month, .year], from: date)
                guard let day = partsOfDate.day, let month = partsOfDate.month, let year = partsOfDate.year else { continue }
                parts += [String(day), Self.months[month - 1], String(year), String(format: "%02d %02d", month, day)]
            }
            return parts.joined(separator: " ")
        }

        func score(_ record: SearchRecord, focus: Set<String>) -> Int? {
            if terms.isEmpty { return 0 }
            let meta = record.metadata
            let title = TextMatch.canonical(record.title)
            lazy var classification = TextMatch.canonical([meta.type, meta.owner, meta.vehicle, meta.authority,
                                                           meta.organization, meta.property].joined(separator: " "))
            lazy var secondary = TextMatch.canonical(([record.filename, record.folder, meta.summary]
                + meta.tags + meta.keywords + meta.languages).joined(separator: " ")) + " " + dateText(record)
            var total = 0
            for term in terms {
                var best = TextMatch.quality(term, value: title) * 5
                if best < 20 { best = max(best, TextMatch.quality(term, value: classification) * 4) }
                if best < 15 { best = max(best, TextMatch.quality(term, value: secondary) * 3) }
                if best == 0 {
                    for page in record.pages {
                        if Task.isCancelled { return nil }
                        if TextMatch.contains(term, in: TextMatch.fold(page)) {
                            best = 3
                            break
                        }
                        // Full text matches above cover every page. Limit the additional
                        // edit-distance pass to headings so search scales with large files.
                        guard term.count >= 5 || term == "w2" else { continue }
                        let heading = TextMatch.canonical(String(page.prefix(160)))
                        if TextMatch.quality(term, value: heading) > 0 { best = 1; break }
                    }
                }
                guard best > 0 else { return nil }
                total += focus.contains(term) ? best * 2 : best
            }
            if title == phrase { total += 20 }
            return total
        }
    }
}

enum DuplicateDetector {
    static func similar(to candidate: SearchRecord, in records: [SearchRecord]) -> UUID? {
        let signature = fingerprint(candidate)
        guard signature.count >= 5 else { return nil }
        var best: (id: UUID, score: Double)?
        for record in records where record.id != candidate.id {
            if Task.isCancelled { return nil }
            let a = record.metadata
            let b = candidate.metadata
            if !a.owner.isEmpty && !b.owner.isEmpty && TextMatch.fold(a.owner) != TextMatch.fold(b.owner) { continue }
            if let date = a.issueDate, let other = b.issueDate, !Calendar.current.isDate(date, inSameDayAs: other) {
                continue
            }
            let other = fingerprint(record)
            guard !other.isEmpty else { continue }
            let shared = signature.intersection(other).count
            let similarity = Double(shared * 2) / Double(signature.count + other.count)
            let typeMatches = !a.type.isEmpty && TextMatch.fold(a.type) == TextMatch.fold(b.type)
            let issuerMatches = !a.organization.isEmpty && TextMatch.fold(a.organization) == TextMatch.fold(b.organization)
            let titleMatches = TextMatch.fold(candidate.title) == TextMatch.fold(record.title)
            let score = similarity + (typeMatches ? 0.04 : 0) + (issuerMatches ? 0.04 : 0) + (titleMatches ? 0.03 : 0)
            guard score >= 0.8, score > best?.score ?? 0 else { continue }
            best = (record.id, score)
        }
        return best?.id
    }

    private static func fingerprint(_ record: SearchRecord) -> Set<Int> {
        var result = Set<Int>()
        var previous: Int?
        var remaining = 600
        for page in record.pages.prefix(8) where remaining > 0 {
            let excerpt = TextMatch.fold(String(page.prefix(4096)))
            let words = excerpt.utf8.split(maxSplits: remaining) { byte in
                byte < 128 && !(48...57).contains(byte) && !(97...122).contains(byte)
            }
            for word in words.prefix(remaining) {
                var token = Hasher()
                for byte in word { token.combine(byte) }
                let current = token.finalize()
                var pair = Hasher()
                pair.combine(previous)
                pair.combine(current)
                result.insert(pair.finalize())
                previous = current
                remaining -= 1
            }
        }
        return result
    }
}

private enum TextMatch {
    /// ASCII has a single byte representation after folding. Search that representation
    /// directly, retaining Foundation's canonical-equivalence handling for Unicode pages.
    static func contains(_ term: String, in text: String) -> Bool {
        if text.utf8.count == text.utf16.count {
            if text.utf8.count > 256 * 1024 {
                return text.range(of: term, options: .literal) != nil
            }
            return Data(text.utf8).range(of: Data(term.utf8)) != nil
        }
        return text.contains(term)
    }

    static func name(_ value: String) -> String {
        fold(value).replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func pairs(_ word: String) -> Set<String> {
        guard (5...40).contains(word.count), word.allSatisfy(\.isLetter) else { return [] }
        return Set(zip(word, word.dropFirst()).map { String([$0, $1]) })
    }

    static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                       locale: Locale(identifier: "en_US_POSIX"))
    }

    static func canonical(_ input: String) -> String {
        words(input).joined(separator: " ")
    }

    static func words(_ input: String) -> [String] {
        let string = fold(input)
        let compact: String
        if string.utf8.count == string.utf16.count {
            // Folded ASCII only needs alphanumeric runs separated by one space.
            var bytes = [UInt8]()
            bytes.reserveCapacity(string.utf8.count)
            var separator = false
            let stripped = string.replacingOccurrences(of: "'s", with: "", options: .literal)
            for byte in stripped.utf8 {
                if (48...57).contains(byte) || (97...122).contains(byte) {
                    if separator { bytes.append(32); separator = false }
                    bytes.append(byte)
                } else {
                    separator = !bytes.isEmpty
                }
            }
            compact = String(decoding: bytes, as: UTF8.self)
        } else {
            compact = string.replacingOccurrences(of: "’s", with: "").replacingOccurrences(of: "'s", with: "")
                .split { !$0.isNumber && !$0.isLetter }.joined(separator: " ")
        }
        let normalized = compact
            .replacingOccurrences(of: "green card", with: "permanent resident card", options: .literal)
            .replacingOccurrences(of: "paystub", with: "pay stub", options: .literal)
            .replacingOccurrences(of: "pay slip", with: "pay stub", options: .literal)
            .replacingOccurrences(of: "w 2", with: "w2", options: .literal)
        return normalized.split(separator: " ").map {
            switch $0 {
            case "policies": "policy"
            case "stubs": "stub"
            case "cards": "card"
            case "passports": "passport"
            case "leases": "lease"
            case "bills": "bill"
            case "receipts": "receipt"
            case "statements": "statement"
            case "licenses": "license"
            case "registrations": "registration"
            case "electric": "electricity"
            default: String($0)
            }
        }
    }

    static func quality(_ term: String, value: String) -> Int {
        if value == term { return 5 }
        if value.hasPrefix(term) { return 4 }
        if contains(term, in: value) { return 3 }
        guard (5...40).contains(term.count), term.allSatisfy(\.isLetter) else { return 0 }
        return value.split(separator: " ").contains { near(term, $0) } ? 1 : 0
    }

    /// A single insertion, deletion, replacement or adjacent transposition.
    private static func near(_ term: String, _ token: Substring) -> Bool {
        // A single edit cannot affect both ends of a word of five letters or more.
        guard term.first == token.first || term.last == token.last else { return false }
        guard abs(term.count - token.count) <= 1, token.allSatisfy(\.isLetter) else { return false }
        let a = Array(term)
        let b = Array(token)
        let first = zip(a, b).prefix { $0 == $1 }.count
        guard first < min(a.count, b.count) else { return true }
        if a.count > b.count { return a.dropFirst(first + 1).elementsEqual(b.dropFirst(first)) }
        if a.count < b.count { return a.dropFirst(first).elementsEqual(b.dropFirst(first + 1)) }
        if a.dropFirst(first + 1).elementsEqual(b.dropFirst(first + 1)) { return true }
        guard first + 1 < a.count else { return false }
        return a[first] == b[first + 1] && b[first] == a[first + 1]
            && a.dropFirst(first + 2).elementsEqual(b.dropFirst(first + 2))
    }
}
