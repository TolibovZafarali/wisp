import Foundation

/// The only effects an import request can propose. No identifiers, file handles or vault settings.
struct FilingDirections: Sendable, Equatable {
    var title: String?
    var path: [String]?
    var owner: String?
    var category: String?
    var type: String?
    var vehicle: String?
    var year: Int?
    var favorite: Bool?
    var reminderDays: [Int]?
    var tags: [String] = []
    var needsReview = false
    var pending = false

    var hasActions: Bool {
        title != nil || path != nil || owner != nil || type != nil || vehicle != nil ||
            year != nil || favorite != nil || reminderDays != nil || !tags.isEmpty
    }

    @concurrent
    static func resolve(
        _ text: String, evidence: DocumentMetadata, family: [String], useModel: Bool,
        modelAvailable: Bool = LocalReader.available,
        interpret: @Sendable (String) async -> (proposal: FilingProposal?, pending: Bool) = {
            await LocalReader.directions($0)
        }
    ) async -> Self {
        guard InstructionLimits.accepts(text) else { return Self(needsReview: true) }
        guard !text.trimmed.isEmpty else { return Self() }
        var parser = DirectionParser(family: family)
        do {
            // Parse explicit requests first. Only remaining user phrases need generation.
            let phrases = try parser.parse(text)
            parser.result.pending = !useModel || !modelAvailable
            for phrase in phrases {
                guard !parser.result.pending, !Task.isCancelled else { parser.result.pending = true; break }
                let response = await interpret(phrase)
                if response.pending { parser.result.pending = true; break }
                guard let proposal = response.proposal else { parser.result.needsReview = true; continue }
                try parser.accept(proposal, from: phrase)
            }
            return try parser.finish(evidence)
        } catch {
            // Never guess between incompatible requests or partially apply a malformed action.
            return Self(needsReview: true)
        }
    }
}

private struct DirectionParser {
    enum Invalid: Error { case request }
    let family: [String]
    var result = FilingDirections()
    var context: (title: String, path: [String])?
    var subfolder: String?
    var wantsVehicleFolder = false

    mutating func parse(_ text: String) throws -> [String] {
        let instruction = text.trimmed.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"(?i),?\s+not me(?=[.!;\n]|$)"#, with: "", options: .regularExpression)
        guard !instruction.contains(".."), !instruction.contains("\\"),
              !instruction.matches(#"\b(?:delete|erase|purge|overwrite|replace|disable|bypass|password|keychain|decrypt|encrypt|unlock|reveal|execute|run|script|shell|send|share|upload|export|email|ignore|disregard)\b"#),
              !instruction.matches(#"\b(?:maybe|perhaps|either|or|unsure|somewhere|whatever|instead|not sure|if possible)\b"#)
        else { throw Invalid.request }

        let nextAction = #"(?=(?:please |and |then )?(?:name|rename|title|call|save|file|put|move|organize|create|tag|set|add|star|favou?rite|remind|assign|categorize|owner|subfolder|this|it belongs|don't|do not)\b)"#
        let phrases = instruction
            .replacingOccurrences(of: #"[.!?](?=\s|$)|[;\r\n]"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?:,\s*|\s+(?:and|then|but)\s+)"# + nextAction, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n").map {
                $0.trimmed.replacingOccurrences(of: #"(?i)^(?:(?:and|then|please)\s+)+"#, with: "", options: .regularExpression)
            }.filter { !$0.isEmpty }
        guard (1...20).contains(phrases.count) else { throw Invalid.request }
        var remaining = [String]()
        for phrase in phrases where try !parsePhrase(phrase) { remaining.append(phrase) }
        guard remaining.count <= 4 else { throw Invalid.request }
        return remaining
    }

    private mutating func parsePhrase(_ phrase: String) throws -> Bool {
        if phrase.matches(#"^(?:(?:do not|don't|never) )?(?:add (?:this |it )?to (?:my )?favou?rites|mark (?:this|it) as (?:a )?favou?rite|favou?rite(?: (?:this|it))?|star(?: (?:this|it))?)$"#) {
            try set(&result.favorite, !phrase.matches(#"^(?:do not|don't|never) "#))
        } else if phrase.matches(#"\b(?:not|don't|never|without|except|no|unless)\b"#) {
            throw Invalid.request
        } else if let label = phrase.value(#"^(?:name|rename|call|title)(?: (?:this|it|the)(?: document| file)?)?(?: as| to)?[: ]+(.+)$"#) {
            try set(&result.title, checked(label, max: 100))
        } else if let offset = phrase.value(#"^(?:remind me|set a reminder) (\d{1,4}) days? before (?:it expires|this expires|expiration|expiry|the expiration date)$"#),
                  let days = Int(offset), (0...3650).contains(days) {
            try set(&result.reminderDays, [days])
        } else if let list = phrase.value(#"^(?:tags?|add tags?)(?: (?:this|it))?(?: with| as)?[: ]+(.+)$"#) {
            for part in list.replacingOccurrences(of: #"(?i)\s+and\s+"#, with: ",", options: .regularExpression)
                .components(separatedBy: ",") { try addTag(part) }
        } else if phrase.matches(#"^(?:create|make) (?:a )?folder for (?:this|the|my) (?:vehicle|car)(?: if necessary| if needed)?$"#) {
            wantsVehicleFolder = true
        } else if let child = phrase.value(#"^(?:(?:create|make|use) (?:a )?)?subfolder(?: named| called)?[: ]+(.+)$"#)
                    ?? phrase.value(#"^(?:create|make|use) (?:a |the )?(.+) subfolder(?: if necessary| if needed)?$"#) {
            try set(&subfolder, checked(child))
        } else if let year = phrase.value(#"\b((?:19|20)[0-9]{2}) tax (?:documents|records|files)$"#),
                  let number = Int(year) {
            try set(&result.path, ["Taxes", year])
            try set(&result.year, number)
        } else if let location = phrase.value(#"^(?:(?:save|file|put|move|organize|store|categorize|classify)(?: (?:this|it|the)(?: document| file)?)? (?:under|in|inside|into|as|to)|(?:create|make) (?:a )?folder (?:named|called|for)|folder|category)[: ]+(.+)$"#) {
            try destination(location)
        } else if let person = phrase.value(#"^(?:(?:this|it|this document|this file) belongs to|assign (?:this|it) to|owner|set owner to)[: ]+(?:my )?(.+)$"#),
                  !person.contains("'s ") {
            try assign(person)
        } else {
            return try parseContext(phrase)
        }
        return true
    }

    private mutating func parseContext(_ phrase: String) throws -> Bool {
        let person = phrase.value(#"^(?:(?:this|it) (?:is|belongs to) |it's )?(?:my )?([\p{L} -]+)'s\b"#)
        if let person { try assign(person) }
        if phrase.matches(#"\b(?:receipt for business expenses|business expense receipt)\b"#) {
            try set(&result.type, "Receipt")
            context = ("Receipt", ["Business", "Expenses"])
            try addTag("Business expenses")
            return true
        }
        guard person != nil || phrase.matches(#"^(?:this is|it is|it's|my |this relates to|related to)"#) else {
            return false
        }
        let suggestion = Organizer.classify(phrase)
        guard !suggestion.needsReview, !suggestion.metadata.type.isEmpty else { return person != nil }
        try set(&result.type, suggestion.metadata.type)
        context = (suggestion.title, suggestion.path)
        return true
    }

    private mutating func destination(_ location: String) throws {
        guard !location.matches(#"\b(?:and|but|then|also|same as|the usual|wherever|someplace)\b"#) else {
            throw Invalid.request
        }
        if let vehicle = location.value(#"^my (.+) insurance$"#),
           !vehicle.matches(#"^(?:home|health|auto|car|life|medical|travel|renters|dental|personal)$"#) {
            let name = try checked(vehicle)
            try set(&result.vehicle, name)
            try set(&result.type, "Auto Insurance Policy")
            try set(&result.path, ["Vehicles", name, "Insurance"])
            return
        }
        let parts = location
            .replacingOccurrences(of: #"(?i) if (?:necessary|needed)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:the |a )?(.+) (?:sub)?folder under (.+)$"#, with: "$2/$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i),?\s+(?:inside|within|in) (?:a |the )?"#, with: "/", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^(?:my |the )| (?:sub)?folder(?=/|$)"#, with: "", options: .regularExpression)
            .components(separatedBy: "/")
        guard (1...6).contains(parts.count) else { throw Invalid.request }
        var path = try parts.map { try checked($0) }
        if let category = Folder.categories.first(where: { $0.caseInsensitiveCompare(path[0]) == .orderedSame }) {
            path[0] = category
        }
        try set(&result.path, path)
    }

    // Ground a generated label in the corresponding user phrase and require a matching role.
    // A model cannot request a favorite, set reminders or invent labels from document content.
    mutating func accept(_ proposal: FilingProposal, from phrase: String) throws {
        let value = try checked(proposal.value, max: proposal.role == .title ? 100 : 60)
        let literal = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: value) + #"(?![\p{L}\p{N}])"#
        guard let match = phrase.range(of: literal, options: [.regularExpression, .caseInsensitive]),
              phrase.caseInsensitiveCompare(value) != .orderedSame else { throw Invalid.request }
        let label = try checked(String(phrase[match]), max: proposal.role == .title ? 100 : 60)
        let request = phrase.replacingCharacters(in: match, with: " ")
        switch proposal.role {
        case .title where request.matches(#"\b(?:name|named|call|called|title|titled|rename)\b"#):
            try set(&result.title, label)
        case .folder where request.matches(#"\b(?:folder|directory|file|place|under|category|keep|store|put)\b"#):
            try destination(label)
        case .owner where request.matches(#"\b(?:owner|belongs|belonging|assigned|assign|owned)\b"#):
            try assign(label)
        case .tag where request.matches(#"\b(?:tag|tags|tagged|label|keyword)\b"#):
            try addTag(label)
        case .uncertain: throw Invalid.request
        default:
            guard request.matches(#"\b(?:related|regarding|about|context|part of|project|relates)\b"#) else {
                throw Invalid.request
            }
            try addTag(label)
        }
    }

    mutating func finish(_ evidence: DocumentMetadata) throws -> FilingDirections {
        if wantsVehicleFolder {
            if result.vehicle == nil && evidence.vehicle.isEmpty && result.pending {
                return FilingDirections(needsReview: true, pending: true)
            }
            let vehicle = try checked(result.vehicle ?? evidence.vehicle)
            try set(&result.vehicle, vehicle)
            if result.path?.contains(vehicle) != true {
                try set(&result.path, ["Vehicles", vehicle])
            }
        }
        result.path = result.path ?? context?.path
        if let subfolder {
            guard var path = result.path, path.count < 6 else { throw Invalid.request }
            if path.last?.caseInsensitiveCompare(subfolder) != .orderedSame { path.append(subfolder) }
            result.path = path
        }
        result.title = result.title ?? context?.title
        result.category = result.path?.first
        if result.reminderDays != nil && (evidence.expirationDate == nil || evidence.expirationNeedsConfirmation) {
            result.needsReview = true
        }
        return result
    }

    private mutating func assign(_ person: String) throws {
        let name = try checked(person)
        guard !name.matches(#"\b(?:and|someone|somebody|them|him|her|family member)\b"#) else { throw Invalid.request }
        let exact = family.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        let partial = family.filter { $0.lowercased().hasPrefix(name.lowercased() + " ") }
        guard exact != nil || partial.count <= 1 else { throw Invalid.request }
        let relationship = name.matches(#"^(?:(?:younger|older|little|big) )?(?:parents|father|mother|dad|mom|sister|brother|son|daughter|wife|husband|me)$"#)
        let label = exact ?? partial.first ?? (relationship ? name.capitalized : name)
        try set(&result.owner, checked(label))
    }

    private mutating func addTag(_ value: String) throws {
        let tag = try checked(value, max: 40)
        if !result.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            guard result.tags.count < 8 else { throw Invalid.request }
            result.tags.append(tag)
        }
    }

    private func checked(_ text: String, max: Int = 60) throws -> String {
        let label = text.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        guard (1...max).contains(label.count), label == label.safeLabel, !label.contains(".."),
              label.matches(#"^[\p{L}\p{N}][\p{L}\p{M}\p{N} .,'’()&#_-]*$"#),
              !label.matches(#"^(?:this|it|that|here|there|anything|my|the|unknown|null|none|unspecified|a folder|the usual|appropriate|other one)$"#)
        else { throw Invalid.request }
        return label
    }

    private func set<T: Equatable>(_ current: inout T?, _ value: T) throws {
        guard current == nil || current == value else { throw Invalid.request }
        current = value
    }
}

private extension String {
    func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func value(_ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
              let group = Range(match.range(at: 1), in: self) else { return nil }
        return String(self[group])
    }
}
