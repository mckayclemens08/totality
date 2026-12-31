import CoreTransferable
import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

extension DBFilter {
    /// The filter in three parts that read as a sentence: "Status", "is not", "Done".
    func words(_ properties: [DBProperty]) -> (name: String, op: String, value: String) {
        let property = properties.first { $0.id == self.property }
        let shown: String = switch property?.kind {
        case _ where !op.needsValue: ""
        // A filter with nothing chosen hides nothing.
        case _ where value.isEmpty: property?.kind == .person ? "anyone" : "anything"
        case .person: "@\(value)"
        case .date: DBDay.short(value) ?? value
        default: value
        }
        return (property?.name ?? "Property", op.phrase, shown)
    }

    func sentence(_ properties: [DBProperty]) -> String {
        let words = words(properties)
        return [words.name, words.op, words.value].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension DBFilter.Op {
    var phrase: String {
        switch self {
        case .is: "is"
        case .isNot: "is not"
        case .contains: "contains"
        case .isEmpty: "is empty"
        case .isNotEmpty: "is not empty"
        case .onOrBefore: "is on or before"
        case .onOrAfter: "is on or after"
        case .greaterThan: "is more than"
        case .lessThan: "is less than"
        case .isChecked: "is checked"
        case .isNotChecked: "is not checked"
        }
    }
}

extension DBView {
    func filterTitle(_ properties: [DBProperty]) -> String {
        guard let first = filters.first else { return "Filter" }
        return filters.count == 1 ? first.sentence(properties) : "\(filters.count) filters"
    }

    /// What saving this view keeps, in one line.
    func savedSummary(_ properties: [DBProperty]) -> String {
        var parts = [layout.name]
        if !filters.isEmpty { parts.append(filterTitle(properties)) }
        if sort != nil { parts.append(sortTitle(properties)) }
        if let group = properties.first(where: { $0.id == groupBy }) { parts.append("Grouped by \(group.name)") }
        return parts.joined(separator: " · ")
    }

    func sortTitle(_ properties: [DBProperty]) -> String {
        guard let sort, let property = properties.first(where: { $0.id == sort.property }) else { return "Sort" }
        return "\(property.name) \(sort.ascending ? "↑" : "↓")"
    }
}

#if DEBUG
extension DatabaseDocView {
    /// Puts a made-up database on the screen a picture asked for. Menus can't be opened from here, so their
    /// ids show the screen they open over.
    func showSample() {
        guard let samplePage, let status = statusProperty else { return }
        current.filters = [DBFilter(property: status.id, op: .isNot, value: "Done")]
        current.layout = switch samplePage {
        case "db-board": .board
        case "db-gal": .gallery
        case "db-cal": .calendar
        case "db-time": .timeline
        default: .table
        }
        switch samplePage {
        case "db-type": retyping = status
        case "db-save": showingSave = true
        case "db-filter": showingFilter = true
        case "db-row": editing = state.rows.first
        case "forms": showingForms = true
        case "form":
            openingForm = state.forms.first?.id
            showingForms = true
        case "rules":
            if let docID = state.docID, let schema = state.schema {
                sampleRules = DatabaseSample.gardenRules(docID: docID, schema: schema)
                showingAutomations = true
            }
        case "db-export": showingExport = true
        default: break
        }
    }
}
#endif

/// The database as a spreadsheet, written only when it's shared or saved.
struct DatabaseSpreadsheet: Transferable {
    let title: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { $0.data }
            .suggestedFileName { "\($0.title.replacingOccurrences(of: "/", with: "-")).csv" }
    }

    /// The mark at the start tells Excel the file is UTF-8; without it, accents come out wrong.
    var data: Data { Data(("\u{FEFF}" + text).utf8) }
}

/// Says the file isn't encrypted before it's made (mockup db-export).
struct DatabaseExportSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.s4) {
                ExportWarning("spreadsheet")
                Spacer(minLength: 0)
                ShareFilePill("Make the file", item: DatabaseSpreadsheet(title: title, text: text), name: title)
            }
            .padding(Space.s4)
            .background(Backdrop())
            .sheetHeader("Export", onClose: { dismiss() })
        }
        .halfSheet()
    }
}

/// Filters as sentences (mockup db-filter). Each word that can change is its own menu.
struct DatabaseFilterSheet: View {
    @Binding var view: DBView
    let properties: [DBProperty]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: 0) {
                        if view.filters.count > 1 {
                            Toggle("Match all filters", isOn: $view.matchAll).toggleStyle(GlassToggleStyle())
                                .padding(.vertical, Space.s3)
                            RowLine()
                        }
                        ForEach($view.filters) { $filter in
                            row($filter).padding(.vertical, Space.s2)
                            RowLine()
                        }
                        if view.filters.count < DBLimits.filters, let first = properties.first {
                            Button {
                                view.filters.append(DBFilter(property: first.id, op: DBFilter.Op.choices(for: first.kind)[0]))
                            } label: {
                                Label("Add", systemImage: "plus")
                                    .frame(maxWidth: .infinity, minHeight: Space.s6, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityLabel("Add filter")
                        }
                    }
                    .itemCard()
                    if view.groupBy != nil || view.layout == .board {
                        Toggle("Hide empty groups", isOn: $view.hideEmptyGroups).toggleStyle(GlassToggleStyle())
                            .itemCard()
                    }
                }
                .font(Typeface.callout)
                .padding(Space.s4)
                .foregroundStyle(theme.textPrimary.color)
            }
            .background(Backdrop())
            .sheetHeader("Filter", onClose: { dismiss() })
        }
        .halfSheet()
    }

    private func row(_ filter: Binding<DBFilter>) -> some View {
        HStack(spacing: Space.s2) {
            // Large text stacks the words instead of cutting them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s1) { parts(filter) }
                VStack(alignment: .leading, spacing: Space.s1) { parts(filter) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HeaderButton("Remove filter", systemImage: "minus.circle") {
                view.filters.removeAll { $0.id == filter.wrappedValue.id }
            }
        }
    }

    @ViewBuilder
    private func parts(_ filter: Binding<DBFilter>) -> some View {
        let property = properties.first { $0.id == filter.wrappedValue.property }
        let words = filter.wrappedValue.words(properties)
        Menu(words.name) {
            ForEach(properties) { p in
                Button(p.name) { filter.wrappedValue = DBFilter(id: filter.wrappedValue.id, property: p.id, op: DBFilter.Op.choices(for: p.kind)[0]) }
            }
        }
        Menu {
            ForEach(DBFilter.Op.choices(for: property?.kind ?? .text), id: \.self) { op in
                Button(op.name) { filter.wrappedValue.op = op }
            }
        } label: {
            Text(words.op).fontWeight(.semibold)
        }
        if filter.wrappedValue.op.needsValue {
            if property?.kind == .date {
                DateTimeField("Date", selection: Binding {
                    DBDay.date(filter.wrappedValue.value) ?? Date()
                } set: {
                    filter.wrappedValue.value = DBDay.text($0)
                }, displayedComponents: .date)
                .onAppear { if filter.wrappedValue.value.isEmpty { filter.wrappedValue.value = DBDay.text(Date()) } }
            } else if property?.kind == .select, let property {
                Menu(words.value) {
                    ForEach(property.options, id: \.self) { option in Button(option) { filter.wrappedValue.value = option } }
                }
            } else {
                TextField("", text: filter.value,
                          prompt: Text(property?.kind == .person ? "anyone" : "anything").foregroundStyle(Theme.current.textTertiary.color))
                    .accessibilityLabel("\(words.name) value")
            }
        }
    }
}
