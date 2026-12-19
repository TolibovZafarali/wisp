import SwiftUI

struct FolderChoice: View {
    let label: String
    @Binding var selection: UUID?
    var excluding: UUID?
    var root = "Unfiled"
    @Environment(Library.self) private var library

    var body: some View {
        Menu {
            Button(root) { selection = nil }
            ForEach(options) { folder in
                Button(library.state.path(folder.id)) { selection = folder.id }
            }
        } label: {
            ChoiceLabel(title: label, value: selection == nil ? root : library.state.path(selection))
        }.plainMenu()
    }

    private var options: [Folder] {
        let library = library.state
        return library.folders.filter { folder in
            excluding == nil || !library.lineage(folder.id).contains { $0.id == excluding }
        }.sorted { library.path($0.id).localizedStandardCompare(library.path($1.id)) == .orderedAscending }
    }
}

private struct ChoiceLabel: View {
    let title: String
    let value: String
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        layout {
            Text(title).font(.body.weight(.medium)).layoutPriority(1)
            if !stacked { Spacer() }
            MenuValue(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct FolderEditor: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var folder: Folder
    @State private var issue: String?
    private let icons = ["folder", "person", "person.2", "house", "car", "cross.case", "creditcard", "key",
                         "shield", "doc.text", "graduationcap", "building.2", "briefcase", "globe", "heart", "archivebox"]
    var body: some View {
        FormPanel(title: library.state.folder(folder.id) == nil ? "New folder" : "Edit folder") {
            LabeledField("Folder name", $folder.name)
            FolderChoice(label: "Location", selection: $folder.parent, excluding: folder.id, root: "Folders")
            SectionHeading("Icon")
            ViewThatFits(in: .horizontal) {
                iconGrid(columns: 8)
                iconGrid(columns: 4)
            }
            .frame(maxWidth: .infinity)
            if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
            Button {
                Task {
                    do {
                        try await library.update { state in
                            if let old = state.folder(folder.id), old.revision.id != folder.revision.id { throw LibraryError.busy }
                            guard !state.removedFolders.contains(folder.id) else { throw LibraryError.missing }
                            try state.putFolder(folder)
                        }
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }
            } label: {
                Text("Save folder").frame(maxWidth: .infinity)
            }
            .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
            .disabled(folder.name.trimmed.isEmpty)
        }
    }

    private func iconGrid(columns: Int) -> some View {
        Grid(horizontalSpacing: columns == 8 ? 5 : 20, verticalSpacing: 10) {
            ForEach(Array(stride(from: 0, to: icons.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(icons.dropFirst(start).prefix(columns), id: \.self) { icon in
                        let selected = icon == folder.icon
                        Button { folder.icon = icon } label: {
                            Image(systemName: icon).font(.system(size: 19, weight: .medium))
                                .frame(width: WispStyle.minimumTap, height: WispStyle.minimumTap)
                                .foregroundStyle(selected ? WispStyle.paper : WispStyle.ink)
                                .background(selected ? WispStyle.ink : WispStyle.surface, in: Circle())
                                .contentShape(Circle())
                                .wispAnimation(.feedback, value: selected)
                        }
                        .buttonStyle(.wispPress)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }
}

struct MovePanel: View {
    let ids: Set<UUID>
    @Environment(Library.self) var library
    @Environment(Browser.self) var browser
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var issue: String?
    var body: some View {
        FormPanel(title: "Move documents") {
            FolderChoice(label: "Destination", selection: $selection)
            Button {
                Task {
                    do {
                        try await library.move(ids, to: selection)
                        browser.finishSelection()
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }
            } label: {
                Text("Move here").frame(maxWidth: .infinity)
            }
            .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
            if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

struct FilterPanel: View {
    @Environment(Browser.self) var browser
    @Environment(Library.self) var library
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        @Bindable var nav = browser
        FormPanel(title: "Filters") {
            MediaPicker(title: "Added", value: $nav.filters.added)
            MediaPicker(title: "Expiration", value: $nav.filters.expiration)
            FolderChoice(label: "Folder", selection: $nav.filters.folderID, root: "All folders")
            choices("Owner", value: $nav.filters.owner, values: library.state.active.map(\.metadata.owner))
            choices("Type", value: $nav.filters.type, values: library.state.active.map(\.metadata.type))
            Toggle("Favorites only", isOn: $nav.filters.favorite)
            HStack(spacing: 12) {
                Button("Reset") { nav.filters = Filters() }.buttonStyle(WispButtonStyle())
                Button { dismiss() } label: {
                    Text("Show results").frame(maxWidth: .infinity)
                }.buttonStyle(WispButtonStyle(primary: true))
            }
            .controlSize(.large)
        }
    }

    private func choices(_ name: String, value: Binding<String>, values: [String]) -> some View {
        Menu {
            Button("All") { value.wrappedValue = "" }
            ForEach(Set(values.filter { !$0.isEmpty }).sorted(), id: \.self) { item in
                Button(item) { value.wrappedValue = item }
            }
        } label: {
            ChoiceLabel(title: name, value: value.wrappedValue.isEmpty ? "All" : value.wrappedValue)
        }.plainMenu()
    }
}

extension DocumentMetadata {
    func editedDates(calendar: Calendar = .current) -> Self? {
        if let issueDate, let expirationDate,
           calendar.compare(issueDate, to: expirationDate, toGranularity: .day) == .orderedDescending { return nil }
        // Date-only pickers can retain an invisible time. Match the local noon used for extracted dates.
        var result = self
        result.issueDate = issueDate.map { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: $0) ?? $0 }
        result.expirationDate = expirationDate.map { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: $0) ?? $0 }
        return result
    }
}

struct DetailsEditor: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var document: Document
    @State private var remember = false
    @State private var issue: String?

    var body: some View {
        FormPanel(title: "Document details") {
            if document.filingRequest != nil {
                Text("Filing instructions are pending. Saving details replaces them with your changes.")
                    .font(.callout).foregroundStyle(WispStyle.secondary).wispCard()
            }
            LabeledField("Title", $document.title)
            FolderChoice(label: "Folder", selection: $document.folderID)
            LabeledField("Document type", $document.metadata.type)
            LabeledField("Owner", $document.metadata.owner)
            if !library.preferences.family.isEmpty {
                Menu("Choose family member") {
                    ForEach(library.preferences.family, id: \.self) { person in
                        Button(person) { document.metadata.owner = person }
                    }
                }.plainMenu()
            }
            LabeledField("Organization", $document.metadata.organization)
            LabeledField("Issuing authority", $document.metadata.authority)
            SectionHeading("Search details")
            LabeledField("Tags", list($document.metadata.tags))
            LabeledField("Keywords", list($document.metadata.keywords))
            LabeledField("Vehicle", $document.metadata.vehicle)
            LabeledField("Property", $document.metadata.property)
            LabeledField("Description", $document.metadata.summary)
            SectionHeading("Dates & reminders")
            HStack {
                Text("Year").fontWeight(.medium)
                Spacer()
                TextField("Year", value: $document.metadata.year, format: .number.grouping(.never))
                    .wispField().frame(maxWidth: 130)
            }
            date("Issue date", value: $document.metadata.issueDate)
            date("Expiration date", value: $document.metadata.expirationDate)
            if document.metadata.expirationNeedsConfirmation {
                Label("Check the printed expiration date before saving.", systemImage: "exclamationmark.circle")
                    .font(.callout).wispCard()
            }
            if document.metadata.expirationDate != nil || document.reminderDays?.isEmpty == false {
                if document.metadata.expirationDate == nil {
                    Text("Choose an expiration date to schedule reminders.").font(.footnote)
                }
                Toggle("Use default reminders", isOn: Binding(get: { document.reminderDays == nil },
                    set: { document.reminderDays = $0 ? nil : library.preferences.reminderDays }))
                if document.reminderDays != nil {
                    ForEach(Set([90, 60, 30, 14, 7, 1] + (document.reminderDays ?? [])).sorted(by: >), id: \.self) { day in
                        Toggle(day == 0 ? "On expiration day" : day == 1 ? "1 day before" : "\(day) days before", isOn: Binding(get: {
                            document.reminderDays?.contains(day) == true
                        }, set: { value in
                            document.reminderDays?.removeAll { $0 == day }
                            if value { document.reminderDays?.append(day) }
                        }))
                    }
                }
                if !library.preferences.reminders { Text("Enable reminders in Settings to receive notifications.").font(.footnote) }
            }
            if !document.metadata.type.isEmpty, document.folderID != nil {
                Toggle("Remember this folder for the same type, owner and organization", isOn: $remember)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Original file").font(.headline).accessibilityAddTraits(.isHeader)
                Text(document.originalFilename).font(.body.weight(.medium)).textSelection(.enabled)
                Text(document.created.formatted()).foregroundStyle(WispStyle.secondary)
                if !document.metadata.languages.isEmpty { Text("Languages · " + document.metadata.languages.joined(separator: ", ")) }
                if let bytes = document.current?.byteCount {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                }
            }
            .font(.subheadline).wispCard()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
                Button(action: save) {
                    Text("Save details").frame(maxWidth: .infinity)
                }
                .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
                .disabled(document.title.trimmed.isEmpty)
            }
            .wispAnimation(.feedback, value: issue != nil)
            .padding(.horizontal, WispStyle.Space.page).padding(.vertical, 12)
            .background(WispStyle.paper)
        }
    }

    private func save() {
        Task {
            guard document.title.trimmed == document.title.safeLabel else {
                issue = "Use a short title without private identifiers or path characters."
                return
            }
            guard let metadata = document.metadata.editedDates() else {
                issue = "Check the order of the issue and expiration dates."
                return
            }
            if let year = document.metadata.year, !(1000...9999).contains(year) {
                issue = "Enter a four-digit year."
                return
            }
            var edited = document
            edited.metadata = metadata
            do { try await library.saveDetails(edited, remember: remember); dismiss() }
            catch { issue = error.localizedDescription }
        }
    }

    private func list(_ values: Binding<[String]>) -> Binding<String> {
        Binding(get: { values.wrappedValue.joined(separator: ", ") }, set: { text in
            values.wrappedValue = text.components(separatedBy: ",").map(\.trimmed)
        })
    }

    @ViewBuilder private func date(_ title: String, value: Binding<Date?>) -> some View {
        Toggle(title, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? Date() : nil }))
        if let date = Binding(value) { DatePicker(title, selection: date, displayedComponents: .date).labelsHidden() }
    }
}
