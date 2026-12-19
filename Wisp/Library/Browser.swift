import Foundation
import Observation

enum Destination: String, CaseIterable, Identifiable {
    case home = "Home"
    case folders = "Folders"
    case favorites = "Favorites"
    case opened = "Recently opened"
    case review = "Needs Review"
    case trash = "Recently Deleted"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .home: "house"
        case .folders: "folder"
        case .favorites: "star"
        case .opened: "clock"
        case .review: "tray"
        case .trash: "trash"
        }
    }
}

enum SortMode: String, CaseIterable { case recent = "Newest first", oldest = "Oldest first", name = "Name", reverse = "Name descending" }
enum DateRange: String, CaseIterable { case all = "Any date", week = "Past week", month = "Past month", year = "This year" }
enum Expiry: String, CaseIterable { case all = "Any status", upcoming = "Next 90 days", expired = "Expired", none = "No expiration" }

struct Filters: Equatable {
    var added = DateRange.all
    var expiration = Expiry.all
    var folderID: UUID?
    var owner = ""
    var type = ""
    var favorite = false
    var isActive: Bool { self != Filters() }

    func accepts(_ doc: Document, library: LibraryState, today: Date = .now) -> Bool {
        guard !favorite || doc.favorite, owner.isEmpty || owner == doc.metadata.owner,
              type.isEmpty || type == doc.metadata.type else { return false }
        if let folderID, !library.lineage(doc.folderID).contains(where: { $0.id == folderID }) { return false }
        let day = Calendar.current.startOfDay(for: today)
        switch added {
        case .all: break
        case .year: if !Calendar.current.isDate(doc.created, equalTo: today, toGranularity: .year) { return false }
        case .month: if doc.created < day.addingTimeInterval(-30 * 86400) { return false }
        case .week: if doc.created < day.addingTimeInterval(-7 * 86400) { return false }
        }
        let expires = doc.metadata.expirationNeedsConfirmation ? nil : doc.metadata.expirationDate
        switch expiration {
        case .all: return true
        case .none: return expires == nil
        case .expired: return (expires ?? .distantFuture) < day
        case .upcoming: return expires.map { $0 >= day && $0 <= day.addingTimeInterval(90 * 86400) } ?? false
        }
    }
}

enum Panel {
    case settings, scan, filters
    case reviewImport(ImportRequest)
    case folder(Folder), edit(Document), detail(UUID), move(Set<UUID>)
    case transfer(TransferItem)
}

struct Presentation: Identifiable {
    let id = UUID()
    let panel: Panel
}

@MainActor @Observable
final class Browser {
    var destination = Destination.home
    var folderID: UUID?
    var query = "" { didSet { if oldValue != query { selected = [] } } }
    var sorting = SortMode.recent
    var filters = Filters() { didSet { if oldValue != filters { selected = [] } } }
    var grid = false
    var searchSignal = 0
    var selected = Set<UUID>()
    var selecting = false
    var preview: UUID?
    var panel: Presentation?
    var pickFiles = false
    var pickPhotos = false
    var reviewImports = false
    var deletingFolder: Folder?
    var purging = Set<UUID>()
    var replacing: UUID?

    var tab: BottomNavigation.Item {
        switch destination {
        case .favorites: .favorites
        case .folders: .folders
        default: .home
        }
    }

    func reset() {
        go(.home)
        panel = nil
        pickPhotos = false
        pickFiles = false
        deletingFolder = nil
        purging = []
        replacing = nil
    }

    func go(_ destination: Destination, folder: UUID? = nil) {
        self.destination = destination
        folderID = folder
        filters = Filters()
        query = ""
        preview = nil
        finishSelection()
    }

    func finishSelection() { selecting = false; selected = [] }

    var canSort: Bool {
        query.trimmed.isEmpty && ![.favorites, .opened, .trash].contains(destination)
    }

    // Reject the whole action if a refresh hid any selected item.
    func visibleSelection(in library: LibraryState, results: [UUID]?) -> Set<UUID> {
        guard selecting, !selected.isEmpty else { return [] }
        guard query.trimmed.isEmpty || selected.isSubset(of: results ?? []),
              selected.isSubset(of: scoped(library).map(\.id)) else { return [] }
        return selected
    }

    func show(_ panel: Panel) { self.panel = Presentation(panel: panel) }

    func scoped(_ library: LibraryState) -> [Document] {
        let searching = !query.trimmed.isEmpty
        let candidates = destination == .trash ? library.deleted : library.active
        return candidates.filter { doc in
            guard !filters.isActive || filters.accepts(doc, library: library) else { return false }
            switch destination {
            case .favorites: return doc.favorite
            case .folders:
                if searching {
                    return folderID == nil || library.lineage(doc.folderID).contains { $0.id == folderID }
                }
                return doc.folderID == folderID
            case .opened: return doc.opened != nil
            case .review: return doc.needsReview
            default: return true
            }
        }.sorted { a,b in
            if destination == .opened { return (a.opened ?? .distantPast) > (b.opened ?? .distantPast) }
            if destination == .trash { return (a.deleted ?? .distantPast) > (b.deleted ?? .distantPast) }
            if destination == .favorites { return (a.favoriteOrder ?? 0) < (b.favoriteOrder ?? 0) }
            switch sorting {
            case .recent: return a.created > b.created
            case .oldest: return a.created < b.created
            case .name: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .reverse: return a.title.localizedStandardCompare(b.title) == .orderedDescending
            }
        }
    }

    func folderList(_ library: LibraryState) -> [Folder] {
        guard destination == .folders || destination == .favorites else { return [] }
        return library.folders.filter { folder in
            if destination == .favorites && folder.favoriteOrder == nil { return false }
            if !query.trimmed.isEmpty {
                return (folderID == nil || library.lineage(folder.parent).contains { $0.id == folderID })
                    && folder.name.localizedCaseInsensitiveContains(query.trimmed)
            }
            return destination == .favorites || folder.parent == folderID
        }.sorted {
            if destination == .favorites { return ($0.favoriteOrder ?? 0) < ($1.favoriteOrder ?? 0) }
            let ascending = $0.name.localizedStandardCompare($1.name)
            return sorting == .reverse ? ascending == .orderedDescending : ascending == .orderedAscending
        }
    }
}
