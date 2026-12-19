import Foundation

struct Revision: Codable, Equatable, Sendable {
    var id = UUID()
    var ancestors: Set<UUID> = []

    mutating func advance() {
        ancestors.insert(id)
        id = UUID()
    }

    mutating func include(_ other: Self) {
        ancestors.formUnion(other.ancestors)
        if other.id != id { ancestors.insert(other.id) }
    }

    func contains(_ other: Self) -> Bool { id == other.id || ancestors.contains(other.id) }
}

struct FileVersion: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let filename: String
    let hash: String
    let byteCount: Int
    var date = Date()
    var ext: String { (filename as NSString).pathExtension.lowercased() }
}

/// Present only in the authenticated catalog while the import is awaiting processing.
/// Manual changes take precedence over a request that resumes after an interruption.
struct FilingRequest: Codable, Equatable, Sendable {
    let text: String
    var folderChanged = false
    var favoriteChanged = false
}

/// Keep only the selected fields stable when recognition runs again.
/// Dates, organizations and other printed evidence can still be refreshed.
struct FilingOverrides: Codable, Equatable, Sendable {
    var keepTitle: Bool
    var useFolderCategory: Bool
    var owner: String?
    var type: String?
    var vehicle: String?
    var year: Int?
    var tags: [String]
}

struct Document: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case insurance, lease, payStub, taxReturn, utilityBill, file
    }

    var id = UUID()
    var title: String
    var folder = ""
    var folderID: UUID?
    var created = Date()
    var opened: Date?
    var deleted: Date?
    var favoriteOrder: Double?
    var metadata = DocumentMetadata()
    var versions: [FileVersion] = []
    var pages: [String] = []
    var needsReview = false
    var confirmed = false
    var keepFolder = false
    var forceRecognition = false
    var recognitionRequest: UUID?
    var pending = true
    var modelPending = false
    var filingRequest: FilingRequest?
    var filingOverrides: FilingOverrides?
    var problem: String?
    var similarID: UUID?
    var thumbnail: Data?
    var reminderDays: [Int]?
    var revision = Revision()
    var sampleKind: Kind?
    var sampleDate: String?

    var current: FileVersion? { versions.last }
    var kind: Kind { sampleKind ?? .file }
    var hash: String { current?.hash ?? "" }
    var favorite: Bool { favoriteOrder != nil }
    var originalFilename: String { versions.first?.filename ?? "" }

    var dateLabel: String {
        if let sampleDate { return sampleDate }
        if Calendar.current.isDateInToday(created) { return "Today" }
        if Calendar.current.isDateInYesterday(created) { return "Yesterday" }
        return created.formatted(.dateTime.month(.abbreviated).day())
    }

    var record: SearchRecord {
        SearchRecord(id: id, title: title, filename: versions.map(\.filename).joined(separator: " "),
                     folder: folder, metadata: metadata, pages: pages, added: created, favorite: favorite)
    }

    mutating func append(_ version: FileVersion, editing: Bool = false) {
        versions.append(version)
        if !editing {
            filingRequest = nil
            filingOverrides = nil
        }
        pages = []
        thumbnail = nil
        recognitionRequest = UUID()
        forceRecognition = false
        pending = true
        modelPending = false
        problem = nil
        similarID = nil
        needsReview = false
        if !confirmed { metadata = DocumentMetadata() }
    }

    static func matching(_ query: String, in documents: [Document]) -> [Document] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? documents : documents.filter {
            [$0.title, $0.folder, $0.dateLabel].contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    #if DEBUG
    static let samples = [
        Document(title: "Auto Insurance", folder: "Vehicles", pending: false, sampleKind: .insurance, sampleDate: "Today"),
        Document(title: "Apartment Lease", folder: "Home", pending: false, sampleKind: .lease, sampleDate: "Yesterday"),
        Document(title: "Pay Stub", folder: "Work", pending: false, sampleKind: .payStub, sampleDate: "Dec 12"),
        Document(title: "Tax Return", folder: "Taxes", pending: false, sampleKind: .taxReturn, sampleDate: "Dec 5"),
        Document(title: "Electric Bill", folder: "Home", pending: false, sampleKind: .utilityBill, sampleDate: "Nov 28")
    ]
    #endif
}

struct Folder: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var parent: UUID?
    var icon = "folder"
    var favoriteOrder: Double?
    var revision = Revision()

    static let categories = ["Identity", "Immigration", "Vehicles", "Insurance", "Banking", "Employment",
                             "Taxes", "Healthcare", "Housing", "Education", "Legal", "Business", "Receipts", "Family", "Other"]
    static let defaults = categories.enumerated().map { index, name in
        let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1))!
        return Folder(id: id, name: name, revision: Revision(id: id))
    }
}

struct Preferences: Codable, Equatable, Sendable {
    var lockMinutes = 2
    var biometrics = true
    var automaticFiling = true
    var automaticNaming = true
    var localModel = false
    var useSubfolders = true
    var detectSimilar = true
    var family: [String] = []
    var filingRules: [String: UUID] = [:]
    var reminders = false
    var reminderDays = [30, 7, 1]
    var color = ScanColor.original
    var quality = PDFQuality.original
    var format = ScanFormat.pdf
    var hideThumbnails = false
}

enum LibraryError: String, LocalizedError {
    case locked = "Unlock the vault and try again."
    case busy = "The vault is busy. Try again in a moment."
    case folder = "Choose a unique folder name and a location outside its own subfolders."
    case missing = "The selected item is no longer available."
    case empty = "Choose a file with content."
    case unsupported = "This file type is not supported. The source was left untouched."
    case size = "This operation is too large for the current device. The original is unchanged."
    case invalid = "The file is damaged or cannot be opened in this format."
    case duplicate = "Choose an existing document to compare."
    case unavailable = "This feature requires device configuration. See the installation guide."
    case archive = "Could not build the archive. Export smaller batches."
    case storage = "Not enough free space to finish this operation."
    case restore = "Restore requires an empty vault and the matching recovery key."
    case key = "The recovery key does not match."
    case version = "This vault needs a different version of Wisp. Update Wisp before continuing."
    var errorDescription: String? { rawValue }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var safeLabel: String {
        let clean = self.replacingOccurrences(of: #"[\p{C}/\\:<>|?*]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b[A-Za-z]{0,4}[- ]?\d(?:[- .]?\d){4,}[A-Za-z]*\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return String(clean.prefix(100))
    }
}
