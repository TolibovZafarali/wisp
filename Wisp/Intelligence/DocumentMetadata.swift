import Foundation

struct DocumentMetadata: Codable, Equatable, Sendable {
    var type = ""
    var owner = ""
    var organization = ""
    var authority = ""
    var issueDate: Date?
    var expirationDate: Date?
    var expirationNeedsConfirmation = false
    var year: Int?
    var vehicle = ""
    var property = ""
    var summary = ""
    var tags: [String] = []
    var keywords: [String] = []
    var languages: [String] = []
}

struct FilingSuggestion: Equatable, Sendable {
    var metadata: DocumentMetadata
    var title: String
    var path: [String]
    var needsReview: Bool
    var modelPending: Bool
}

struct SearchRecord: Sendable {
    let id: UUID
    let title: String
    let filename: String
    let folder: String
    let metadata: DocumentMetadata
    let pages: [String]
    let added: Date
    let favorite: Bool
}

enum DocumentTitle {
    /// A manually edited title may include an identifier even when the generated title did not.
    /// Fall back to a neutral stem instead of exporting a partially masked identifier.
    static func exportStem(_ title: String) -> String {
        let label = title.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        guard !label.isEmpty, label.utf8.count <= 140,
              label.range(of: #"[\p{C}/\\:<>|?*"]"#, options: .regularExpression) == nil,
              !label.contains("..") else { return "Document" }
        // Only a few numeric forms are useful in default names. Remove their date/form
        // components for validation, then reject other long, mixed or grouped numbers.
        let subject = label
            .replacingOccurrences(of: #"(?i)^(?:w-2|1040|1099|i-797)(?:\s+–\s+(?:19|20)\d{2})?$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(?:january|february|march|april|may|june|july|august|september|october|november|december)\s+\d{1,2},\s+(?:19|20)\d{2}$"#, with: "", options: .regularExpression)
        let digits = subject.filter(\.isNumber)
        guard digits.count <= 4,
              subject.range(of: #"[\p{L}\p{M}]\p{N}|\p{N}[\p{L}\p{M}]"#, options: .regularExpression) == nil
        else { return "Document" }
        return label
    }
}
