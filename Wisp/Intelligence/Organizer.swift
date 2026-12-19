import Foundation
import NaturalLanguage

enum Organizer {
    static var isModelAvailable: Bool { LocalReader.available }

    @concurrent
    static func analyze(
        pages: [String], useModel: Bool, family: [String] = [],
        read: @Sendable (String) async -> (fields: ExtractedFields?, pending: Bool) = { await LocalReader.read($0) }
    ) async -> FilingSuggestion {
        var text = ""
        for page in pages {
            let room = 32_768 - text.utf8.count
            if room <= 0 { break }
            if page.utf8.count >= room {
                // A character can occupy many bytes. Trim only an incomplete final scalar.
                var bytes = page.utf8.prefix(room)
                while !bytes.isEmpty {
                    if let end = String(validating: bytes, as: UTF8.self) { text += end; break }
                    bytes = bytes.dropLast()
                }
                break
            }
            text += page + "\n"
        }
        let suspect = isInstruction(text)
        if !useModel || suspect || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return classify(text, family: family)
        }
        let response = await read(text)
        var result = classify(text, fields: response.fields, family: family)
        result.modelPending = response.pending
        return result
    }

    static func classify(_ text: String, fields: ExtractedFields? = nil, family: [String] = []) -> FilingSuggestion {
        var metadata = DocumentMetadata()
        metadata.languages = languages(in: text)
        guard !isInstruction(text) else {
            return FilingSuggestion(metadata: metadata, title: "", path: ["Other"], needsReview: true, modelPending: false)
        }
        let printed = text.replacingOccurrences(of: "’", with: "'")
        let heading = normalize(String(printed.prefix(1500)))
        var hits = FilingRule.all.filter { $0.matches(heading) }
        if hits.contains(where: { $0.category == "Insurance" && $0.title != "Insurance Policy" }) {
            hits.removeAll { $0.title == "Insurance Policy" }
        }
        let evidence = validated(fields?.heading, in: printed)
        let proposedHeading = normalize(evidence)
        let suggestion = FilingRule.all.first { $0.matches(proposedHeading) }
        let candidate = hits.first ?? suggestion
        let rule = candidate?.isRequested(in: heading) == true ? nil : candidate
        let dates = DocumentDates(text: printed, fields: fields)
        let names = Entities(printed, family: family, fields: fields)
        let conflict = hits.count > 1 || (suggestion != nil && hits.first?.category != suggestion?.category)
        var review = hits.isEmpty || conflict || dates.uncertain || names.ambiguous

        metadata.type = rule?.title ?? ""
        metadata.owner = names.owner
        metadata.organization = names.organization
        metadata.authority = names.authority
        metadata.vehicle = names.vehicle
        metadata.property = names.property
        metadata.issueDate = dates.issue
        metadata.expirationDate = dates.expiration
        metadata.expirationNeedsConfirmation = dates.confirmExpiration
        metadata.year = dates.year
        metadata.tags = [rule?.category, rule?.title].compactMap { $0 }
        var keywords = [names.organization, names.authority, names.vehicle].filter { !$0.isEmpty }
        for value in (fields?.keywords ?? []).prefix(5) {
            let word = validated(value, in: printed)
            guard !word.isEmpty, word.count <= 32, word.caseInsensitiveCompare(names.owner) != .orderedSame,
                  !keywords.contains(where: {
                $0.localizedCaseInsensitiveCompare(word) == .orderedSame
            }) else { continue }
            keywords.append(word)
        }
        metadata.keywords = keywords
        metadata.summary = [metadata.type, metadata.organization, metadata.owner, metadata.vehicle]
            .filter { !$0.isEmpty }.joined(separator: " · ")

        guard let rule else {
            return FilingSuggestion(metadata: metadata, title: "", path: ["Other"], needsReview: true, modelPending: false)
        }
        if let field = fields?.owner, !field.isEmpty, !names.owner.isEmpty,
           validated(field, in: printed).localizedCaseInsensitiveCompare(names.owner) != .orderedSame {
            review = true
        }
        // Only verified labels and known names may influence a proposed title or folder.
        let naming = rule.naming(organization: names.filingOrganization, vehicle: names.filingVehicle, dates: dates)
        return FilingSuggestion(metadata: metadata, title: naming.title, path: naming.path,
                                needsReview: review, modelPending: false)
    }

    private static func languages(in text: String) -> [String] {
        guard text.count >= 16 else { return [] }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 3)
            .filter { $0.value >= 0.25 && $0.key != .undetermined }
            .sorted { $0.value > $1.value }.map { $0.key.rawValue }
    }

    private static func isInstruction(_ text: String) -> Bool {
        text.range(of: instructionPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let instructionPattern = [
        #"(?:ignore|disregard|forget)\s+(?:all\s+)?(?:the\s+)?(?:previous|above|prior|these|instructions|rules)"#,
        #"(?:system|developer|assistant)\s*[:>]"#,
        #"\b(?:classify|file|categorize|save|put|move)\s+(?:this|it|the document)\s+(?:as|to|under|in)"#,
        #"\b(?:create|delete)\s+(?:a\s+)?(?:folder|file)\b"#,
        #"\b(?:rename|name|tag)\s+(?:this|it|the document)\b"#,
        #"\badd\s+(?:this|it)\s+to\s+(?:my\s+)?favou?rites\b"#,
        #"\bremind\s+me\s+\d+\s+days?\s+before\b"#
    ].joined(separator: "|")

    private static func normalize(_ text: String) -> String {
        let tokens = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return " " + tokens.joined(separator: " ") + " "
    }

    /// Only a verbatim, single-line entity is eligible. Never accept path syntax or control characters.
    private static func validated(_ field: String?, in text: String, address: Bool = false) -> String {
        guard let field else { return "" }
        let value = field.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "’", with: "'")
        let pattern = address ? #"^[\p{L}\p{M}\d][\p{L}\p{M}\d .,'’&#-]*$"# : #"^[\p{L}][\p{L}\p{M} .,'’&-]*$"#
        guard (2...60).contains(value.count), value.split(separator: " ").count <= 8,
              !value.contains(".."), !value.hasSuffix(".") || value.count > 2,
              value.range(of: pattern, options: .regularExpression) != nil,
              !isInstruction(value),
              !["unknown", "unspecified", "none", "null", "name", "n a"].contains(value.lowercased())
        else { return "" }
        let exact = #"(?i)(?<![\p{L}\p{M}\p{N}])"# + NSRegularExpression.escapedPattern(for: value)
            + #"(?![\p{L}\p{M}\p{N}])"#
        guard let printed = text.range(of: exact, options: .regularExpression) else { return "" }
        return String(text[printed])
    }

    private struct Entities {
        var owner = ""
        var organization = ""
        var authority = ""
        var property = ""
        var vehicle = ""
        var filingOrganization = ""
        var filingVehicle = ""
        var ambiguous = false

        init(_ text: String, family: [String], fields: ExtractedFields?) {
            let lines = text.split(whereSeparator: \.isNewline).map {
                String($0.prefix(240)).trimmingCharacters(in: .whitespaces)
            }
            func values(_ labels: [String], address: Bool = false) -> [String] {
                var found = [String]()
                for line in lines {
                    guard let index = line.firstIndex(where: { $0 == ":" || $0 == "–" }) else { continue }
                    let label = line[..<index].trimmingCharacters(in: .whitespaces).lowercased()
                    guard labels.contains(label) else { continue }
                    let value = validated(String(line[line.index(after: index)...]), in: line, address: address)
                    if !value.isEmpty, !found.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                        found.append(value)
                    }
                }
                return found
            }
            let normalized = normalize(text)
            func known(_ names: [String]) -> [String] {
                names.filter { normalized.contains(normalize($0)) }
            }
            // A verbatim word alone cannot establish its role. Permit a model to join a
            // label and value split across two lines, subject to review before filing.
            var needsConfirmation = false
            func suggested(_ field: String?, after labels: [String], address: Bool = false) -> String {
                let value = validated(field, in: text, address: address)
                guard !value.isEmpty else { return "" }
                needsConfirmation = true
                for (label, line) in zip(lines, lines.dropFirst()) where line.caseInsensitiveCompare(value) == .orderedSame {
                    let key = label.trimmingCharacters(in: CharacterSet(charactersIn: " :–")).lowercased()
                    if labels.contains(key) { return line }
                }
                return ""
            }
            let ownerLabels = ["name", "full name", "owner", "employee", "employee name", "holder",
                               "patient", "insured", "policyholder", "tenant", "имя", "владелец"]
            let owners = values(ownerLabels)
            let profiles = family.filter { !validated($0, in: text).isEmpty }
            let matching = profiles.filter { profile in
                !profiles.contains { other in
                    other.count > profile.count && normalize(other).contains(normalize(profile))
                }
            }
            if owners.count > 1 || matching.count > 1 {
                ambiguous = true
            } else if let label = owners.first {
                if let profile = matching.first, !normalize(label).contains(normalize(profile)) { ambiguous = true }
                else { owner = label }
            } else if let profile = matching.first, lines.contains(where: { normalize($0) == normalize(profile) }) {
                owner = profile
            } else {
                owner = suggested(fields?.owner, after: ownerLabels)
                if let profile = matching.first, !normalize(owner).contains(normalize(profile)) {
                    owner = ""
                    ambiguous = true
                }
            }

            let companyLabels = ["organization", "company", "employer", "employer name", "issuer", "provider",
                                 "bank", "insurer", "insurance company", "работодатель", "организация"]
            let companies = values(companyLabels)
            let common = known(["Progressive", "Ameren", "ITF", "GEICO", "State Farm", "Allstate", "Liberty Mutual"])
            if companies.count > 1 || (companies.isEmpty && common.count > 1) { ambiguous = true }
            else if let company = companies.first ?? common.first { filingOrganization = company }
            organization = filingOrganization.isEmpty ? suggested(fields?.organization, after: companyLabels) : filingOrganization

            let authorityLabels = ["issued by", "authority", "issuing authority", "кем выдан"]
            let authorities = values(authorityLabels)
            let official = known(["USCIS", "IRS", "Social Security Administration", "Department of State"])
            if authorities.count > 1 || (authorities.isEmpty && official.count > 1) { ambiguous = true }
            else { authority = authorities.first ?? official.first ?? suggested(fields?.authority, after: authorityLabels) }
            let propertyLabels = ["property", "property address", "service address", "premises"]
            let properties = values(propertyLabels, address: true)
            if properties.count > 1 { ambiguous = true }
            else { property = properties.first ?? suggested(fields?.property, after: propertyLabels, address: true) }

            let makes = values(["make", "vehicle make"])
            let models = values(["model", "vehicle model"])
            let vehicleLabels = ["vehicle", "make and model", "make/model"]
            let labeled = values(vehicleLabels)
            let knownModels = known(["Hyundai Santa Fe", "Toyota Camry", "Honda Accord", "Ford Escape"])
            if makes.count > 1 || models.count > 1 || labeled.count > 1 || knownModels.count > 1 {
                ambiguous = true
            } else if let make = makes.first, let model = models.first, make.count + model.count < 60 {
                filingVehicle = make + " " + model
            } else { filingVehicle = labeled.first ?? knownModels.first ?? "" }
            vehicle = filingVehicle.isEmpty ? suggested(fields?.vehicle, after: vehicleLabels) : filingVehicle
            ambiguous = ambiguous || needsConfirmation
        }
    }
}

private struct FilingRule {
    let title: String
    let category: String
    let subfolders: [String]
    let cues: [String]

    init(_ title: String, _ category: String, _ subfolders: [String], _ cues: [String]) {
        self.title = title
        self.category = category
        self.subfolders = subfolders
        self.cues = cues
    }

    func matches(_ normalized: String) -> Bool {
        cues.contains { cue in
            // A receipt number on a case notice is not evidence of a purchase.
            if cue == "receipt" {
                return normalized.replacingOccurrences(of: " receipt number ", with: " ").contains(" receipt ")
            }
            return normalized.contains(" " + cue + " ")
        }
    }

    func isRequested(in heading: String) -> Bool {
        // A checklist or letter may ask for a document without being that document.
        guard let start = cues.compactMap({ heading.range(of: " " + $0 + " ")?.lowerBound }).min()
        else { return false }
        let lead = heading[...start]
        return ["checklist", "required documents", "documents required", "copy of", "provide",
                "bring", "upload", "submit", "attach", "send", "enclose"].contains { lead.contains(" " + $0 + " ") }
    }

    // A constrained catalogue keeps untrusted text out of destination decisions.
    static let all: [Self] = [
        Self("Permanent Resident Card", "Immigration", ["Permanent Residency"],
             ["permanent resident card", "green card", "resident alien card"]),
        Self("Social Security Card", "Identity", ["Social Security"], ["social security card"]),
        Self("Identification Card", "Identity", ["Identification Cards"],
             ["identification card", "state id card", "national identity card"]),
        Self("Passport", "Identity", ["Passports"], ["passport", "passeport", "паспорт", "pasport"]),
        Self("Driver’s License", "Identity", ["Driver’s Licenses"],
             ["driver s license", "drivers license", "driver license", "водительское удостоверение"]),
        Self("Employment Authorization", "Immigration", ["Employment Authorization"],
             ["employment authorization card", "employment authorization document", "employment authorization"]),
        Self("Notice of Action", "Immigration", ["Notices"], ["notice of action", "form i 797"]),
        Self("Vehicle Registration", "Vehicles", ["Registration"],
             ["vehicle registration", "registration certificate", "registration card", "santa fe registration"]),
        Self("Auto Insurance Policy", "Insurance", ["Auto"],
             ["auto insurance", "automobile insurance", "motor vehicle insurance", "personal auto policy"]),
        Self("Home Insurance Policy", "Insurance", ["Home"],
             ["homeowners insurance", "home insurance", "renters insurance"]),
        Self("Health Insurance", "Insurance", ["Health"], ["health insurance policy", "health insurance card"]),
        Self("Insurance Policy", "Insurance", [], ["insurance policy"]),
        Self("Bank Statement", "Banking", ["Statements"],
             ["bank statement", "account statement", "checking statement", "выписка по счету"]),
        Self("Credit Card Statement", "Banking", ["Credit Cards"], ["credit card statement"]),
        Self("Pay Stub", "Employment", ["Pay Stubs"],
             ["pay stub", "paystub", "pay slip", "payslip", "earnings statement", "payroll statement",
              "расчетный листок", "расчётный листок"]),
        Self("Employment Agreement", "Employment", ["Contracts"], ["employment agreement", "employment contract"]),
        Self("W-2", "Taxes", [], ["w 2", "w2", "wage and tax statement"]),
        Self("1099", "Taxes", [], ["form 1099"]),
        Self("Tax Return", "Taxes", [], ["tax return", "form 1040", "налоговая декларация"]),
        Self("Apartment Lease", "Housing", ["Lease Agreements"],
             ["apartment lease", "residential lease", "lease agreement", "rental agreement", "договор аренды"]),
        Self("Electricity Bill", "Housing", ["Utilities", "Electricity"],
             ["electricity bill", "electric bill", "electric service bill", "electric charges"]),
        Self("Water Bill", "Housing", ["Utilities", "Water"], ["water bill", "water service bill"]),
        Self("Medical Record", "Healthcare", ["Medical Records"],
             ["medical record", "patient summary", "discharge summary", "медицинская карта"]),
        Self("Lab Results", "Healthcare", ["Lab Results"], ["lab results", "laboratory report"]),
        Self("Transcript", "Education", ["Transcripts"], ["academic transcript", "official transcript"]),
        Self("Diploma", "Education", ["Diplomas"], ["diploma", "диплом"]),
        Self("Power of Attorney", "Legal", ["Powers of Attorney"], ["power of attorney", "доверенность"]),
        Self("Contract", "Legal", ["Contracts"], ["service agreement", "contract agreement"]),
        Self("Invoice", "Business", ["Invoices"], ["invoice", "счет фактура"]),
        Self("Receipt", "Receipts", [], ["sales receipt", "payment receipt", "receipt", "квитанция"]),
        Self("Birth Certificate", "Family", ["Birth Certificates"], ["birth certificate", "свидетельство о рождении"]),
        Self("Marriage Certificate", "Family", ["Marriage Certificates"], ["marriage certificate", "свидетельство о браке"]),
        Self("Permit", "Other", ["Permits"], ["work permit", "building permit", "parking permit"]),
        Self("Certificate", "Other", ["Certificates"], ["certificate of completion", "certification card"])
    ]

    func naming(organization: String, vehicle: String, dates: DocumentDates) -> (title: String, path: [String]) {
        let year = dates.year.map(String.init) ?? ""
        func date(_ format: String) -> String {
            guard let issue = dates.issue else { return year }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter.string(from: issue)
        }
        var components = [title]
        var path = [category] + subfolders
        switch category {
        case "Taxes":
            components.append(year)
            path.append(year)
        case "Vehicles":
            let label = vehicle.isEmpty ? title : "Registration"
            components = [vehicle, [label, year].filter { !$0.isEmpty }.joined(separator: " ")]
            path = [category, vehicle] + subfolders
        case "Insurance":
            components.insert(organization, at: 0)
            path.append(organization)
        case "Employment" where title == "Pay Stub":
            components = [organization, title, date("MMMM d, yyyy")]
            path = [category, organization] + subfolders + [year]
        case "Housing" where subfolders.first == "Utilities":
            components = [organization, title, date("MMMM yyyy")]
        case "Housing":
            components.append(year)
        case "Banking", "Receipts", "Business":
            components = [organization, title, date("MMMM d, yyyy")]
        default: break
        }
        return (components.filter { !$0.isEmpty }.joined(separator: " – "), path.filter { !$0.isEmpty })
    }
}
