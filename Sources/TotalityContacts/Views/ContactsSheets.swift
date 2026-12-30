import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// A sheet with a title, Done or Cancel, and the background, the same in every one of Contacts' sheets.
struct ContactsSheet<Content: View, Action: View>: View {
    let title: String
    let cancel: String
    let onCancel: () -> Void
    @ViewBuilder let action: () -> Action
    @ViewBuilder let content: () -> Content

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) { content() }
                    .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(title, close: cancel, onClose: onCancel) {
                action()
            }
        }
        .tint(theme.accent.color)
    }
}

/// A raised list of rows, as on the canvas.
struct RowsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s1)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

// MARK: Search

/// Search across names, numbers, addresses and notes, on this device (tiles hold no text fields, so the
/// tile's Search opens this too).
public struct ContactSearchSheet: View {
    let model: ContactsModel
    let onDone: (ContactCard?) -> Void
    @State private var query = ""

    public init(model: ContactsModel, onDone: @escaping (ContactCard?) -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        let found = query.isEmpty ? [] : ContactSearch.filter(model.live, query: query)
        ContactsSheet(title: "Search contacts", cancel: "Done", onCancel: { onDone(nil) }, action: { EmptyView() }) {
            SearchBox("Name, number, address or note", text: $query)
            if !query.isEmpty, found.isEmpty {
                Text("No contacts match “\(query)”.")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
            if !found.isEmpty {
                RowsCard {
                    ForEach(found) { card in
                        Button { onDone(card) } label: {
                            ContactRow(card: card, summary: ContactSearch.summary(card, upcoming: model.upcoming(for: card), calendar: model.calendar))
                        }
                        .buttonStyle(SoftPress())
                    }
                }
            }
            Text("Search runs on this iPhone. Nothing you type is sent.")
                .font(Typeface.micro)
                .foregroundStyle(Theme.current.textSecondary.color)
        }
    }
}

// MARK: Recently Deleted

struct RecentlyDeletedSheet: View {
    let model: ContactsModel
    let onDone: () -> Void
    @State private var confirmEmpty = false
    @State private var forever: ContactCard?

    var body: some View {
        let theme = Theme.current
        ContactsSheet(title: "Recently deleted", cancel: "Done", onCancel: onDone) {
            if !model.deleted.isEmpty { HeaderPill("Empty") { confirmEmpty = true } }
        } content: {
            if model.deleted.isEmpty {
                EmptyCard("Nothing deleted", systemImage: "trash")
            } else {
                Text("Cards are permanently deleted after 30 days.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                RowsCard {
                    ForEach(model.deleted) { card in
                        HStack(spacing: Space.s3) {
                            PersonFace(photo: card.photo, name: card.shownName, diameter: Space.s6 + Space.s1)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(card.shownName)
                                    .font(Typeface.body.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary.color)
                                Text(deletedLine(card))
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer(minLength: 0)
                            TileButton("Restore", systemImage: "arrow.uturn.backward", isProminent: true) { Task { await model.restore(card) } }
                        }
                        .frame(minHeight: Space.s7 + Space.s1)
                        .contextMenu {
                            Button("Delete permanently", systemImage: "trash", role: .destructive) { forever = card }
                        }
                    }
                }
            }
        }
        .confirmsPermanentDelete(
            "Delete \(model.deleted.count) \(model.deleted.count == 1 ? "contact" : "contacts") permanently?",
            detail: "They’ll be gone from every device. This can’t be undone.", isPresented: $confirmEmpty
        ) { Task { await model.deleteForever(model.deleted.map(\.id)) } }
        .confirmsPermanentDelete(
            $forever, title: { "Delete \($0.shownName) permanently?" }, detail: { _ in "It’ll be gone from every device. This can’t be undone." }
        ) { card in Task { await model.deleteForever([card.id]) } }
    }

    private func deletedLine(_ card: ContactCard) -> String {
        let days = model.daysLeft(card)
        let when = card.deletedAt.map { Birthdays.dayMonth($0, in: model.calendar) } ?? ""
        return "Deleted \(when) · \(days) \(days == 1 ? "day" : "days") left"
    }
}

// MARK: Settings: Update from iPhone and two-way sync

struct ContactsSettingsSheet: View {
    @Bindable var model: ContactsModel
    let onImport: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    let onDone: () -> Void
    @State private var updates: [ContactUpdate]?
    @State private var chosen: Set<UUID> = []
    @State private var isChecking = false

    var syncToggle: some View {
        let theme = Theme.current
        return Toggle(isOn: $model.settingsSync) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Keep both the same").font(Typeface.callout.weight(.semibold))
                Text("Changes go both ways").font(Typeface.homeMusicArtist)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .toggleStyle(GlassToggleStyle())
        .accessibilityHint("Edits sync both ways for cards copied from this iPhone. Notes, labels and username links stay in Totality.")
    }

    var body: some View {
        let theme = Theme.current
        ContactsSheet(title: "iPhone Contacts", cancel: "Close", onCancel: onDone) {
            if model.offersManualCheck, let updates, !updates.isEmpty {
                HeaderPill("Save \(chosen.count)", isProminent: true) {
                    Task {
                        await model.apply(updates.filter { chosen.contains($0.id) })
                        self.updates = nil
                    }
                }
                .disabled(chosen.isEmpty)
            }
        } content: {
            syncToggle
                .itemCard()
                .onChange(of: model.settingsSync) { _, _ in updates = nil; chosen = [] }
                .disabled(!model.canConfigureSync && !model.settingsSync)

            Button(action: onImport) {
                HStack {
                    Text("Bring in people").font(Typeface.callout.weight(.semibold))
                    Spacer()
                    Text("All or chosen").font(Typeface.homeMusicArtist).foregroundStyle(theme.textSecondary.color)
                }
                .frame(minHeight: Space.s6)
                .itemCard()
            }
            .buttonStyle(SoftPress())
            .disabled(!model.canOfferImport)

            if !model.canConfigureSync {
                Text("Totality can’t see your iPhone contacts.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                if model.deviceAccess == .denied { OpenSettingsButton() }
            } else if model.offersManualCheck, let updates {
                if updates.isEmpty {
                    Text("Nothing changed in iPhone Contacts since you copied your cards.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    Text("\(updates.count) \(updates.count == 1 ? "card" : "cards") changed in iPhone Contacts since you copied them. Nothing is saved until you press Save.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    RowsCard {
                        ForEach(updates) { update in
                            Button {
                                if chosen.contains(update.id) { chosen.remove(update.id) } else { chosen.insert(update.id) }
                            } label: {
                                HStack(alignment: .top, spacing: Space.s3) {
                                    Image(systemName: chosen.contains(update.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(chosen.contains(update.id) ? theme.accent.color : theme.textSecondary.color)
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(update.card.shownName)
                                            .font(Typeface.body.weight(.semibold))
                                            .foregroundStyle(theme.textPrimary.color)
                                        ForEach(update.changes, id: \.self) { line in
                                            Text(line)
                                                .font(Typeface.caption)
                                                .foregroundStyle(theme.accent.color)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, Space.s2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityAddTraits(chosen.contains(update.id) ? .isSelected : [])
                        }
                    }
                }
            } else if model.offersManualCheck {
                TileButton(isChecking ? "Checking…" : "Check iPhone Contacts", systemImage: "arrow.triangle.2.circlepath", isProminent: true) {
                    Task {
                        isChecking = true
                        let found = await model.pendingUpdates()
                        defer { isChecking = false }
                        guard model.offersManualCheck else { return }
                        chosen = Set(found.map(\.id))
                        updates = found
                    }
                }
                .disabled(isChecking)
            }
            Text("Saved encrypted. Totality can’t read your address book.")
                .font(Typeface.homeMusicArtist)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        #if os(iOS)
        .presentationDetents(typeSize.isAccessibilitySize || updates != nil ? [.large] :
            model.settingsSync && model.canConfigureSync ? [.height(Space.s8 * 4 + Space.s5), .large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

#if DEBUG
extension ContactsModel {
    public static func sampleShareCard(close: @escaping () -> Void) -> some View {
        let sample = ContactsModel(vault: nil, device: nil)
        sample.applyDebugSample()
        return sample.sampleCardContent(close: close)
    }

    @ViewBuilder private func sampleCardContent(close: @escaping () -> Void) -> some View {
        if let leo = cards.first(where: { $0.username == "leo_marsh" }) {
            ShareCardSheet(model: self, card: leo, onDone: close)
        }
    }

    public func sampleSettings(close: @escaping () -> Void) -> some View {
        ContactsSettingsSheet(model: self, onImport: close, onDone: close)
    }
}
#endif

// MARK: Import

struct ImportSheet: View {
    let model: ContactsModel
    let contacts: [DeviceContact]
    let onDone: () -> Void
    @State private var chosen: Set<String>

    init(model: ContactsModel, contacts: [DeviceContact], onDone: @escaping () -> Void) {
        self.model = model
        self.contacts = contacts
        self.onDone = onDone
        _chosen = State(initialValue: Set(contacts.map(\.id)))
    }

    var body: some View {
        let theme = Theme.current
        ContactsSheet(title: "Choose contacts", cancel: "Cancel", onCancel: onDone) {
            HeaderPill("Copy \(chosen.count)", isProminent: true) {
                let picked = contacts.filter { chosen.contains($0.id) }
                onDone()
                Task { await model.copy(picked) }
            }
            .disabled(chosen.isEmpty)
        } content: {
            Text("Totality copies the contacts you choose and encrypts them on this iPhone. Their iPhone notes aren't copied.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s2) {
                TileButton("Select all", systemImage: "checkmark.circle") { chosen = Set(contacts.map(\.id)) }
                TileButton("Select none", systemImage: "circle") { chosen = [] }
            }
            RowsCard {
                ForEach(contacts) { contact in
                    Button {
                        if chosen.contains(contact.id) { chosen.remove(contact.id) } else { chosen.insert(contact.id) }
                    } label: {
                        HStack(spacing: Space.s3) {
                            Image(systemName: chosen.contains(contact.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(chosen.contains(contact.id) ? theme.accent.color : theme.textSecondary.color)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(contact.name)
                                    .font(Typeface.body.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary.color)
                                if let line = contact.phones.first?.value ?? contact.emails.first?.value {
                                    Text(line)
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: Space.s7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityAddTraits(chosen.contains(contact.id) ? .isSelected : [])
                }
            }
        }
    }
}

/// What a contact file would add, before any of it is.
struct ContactFileSheet: View {
    let model: ContactsModel
    @State private var left: Set<UUID> = []
    @State private var adding = false

    var body: some View {
        let theme = Theme.current
        let picked = Set(model.fileCards.map(\.id)).subtracting(left)
        ContactsSheet(title: model.fileCards.count == 1 ? "Add contact" : "Add contacts", cancel: "Cancel", onCancel: model.dropFileCards) {
            HeaderPill(model.fileCards.count == 1 ? "Add" : "Add \(picked.count)", isProminent: true) {
                adding = true
                Task {
                    await model.addFileCards(picked)
                    adding = false
                }
            }
            .disabled(picked.isEmpty || adding)
        } content: {
            if let notice = model.notice { NoticeLine(text: notice) { model.notice = nil } }
            RowsCard {
                ForEach(model.fileCards) { card in
                    Button {
                        if left.contains(card.id) { left.remove(card.id) } else { left.insert(card.id) }
                    } label: {
                        HStack(alignment: .top, spacing: Space.s3) {
                            Image(systemName: left.contains(card.id) ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle((left.contains(card.id) ? theme.textSecondary : theme.accent).color)
                            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                Text(card.name)
                                    .font(Typeface.body.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary.color)
                                ForEach(card.fileLines, id: \.self) { line in
                                    Text(line)
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, Space.s2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityAddTraits(left.contains(card.id) ? [] : .isSelected)
                }
            }
        }
        .interactiveDismissDisabled(adding)
    }
}

extension ContactCard {
    /// Everything a file says about someone, one line each.
    var fileLines: [String] {
        var lines = company.isEmpty || company == name ? [] : [company]
        lines += phones.map { "\($0.label) · \($0.value)" } + emails.map { "\($0.label) · \($0.value)" }
        lines += addresses.map { "\($0.label) · \($0.oneLine)" }
        if let birthday {
            let day = DateComponents(calendar: .current, year: birthday.year ?? 2000, month: birthday.month, day: birthday.day).date
            let style = Date.FormatStyle.dateTime.month(.wide).day()
            if let day { lines.append("Birthday · " + day.formatted(birthday.year == nil ? style : style.year())) }
        }
        if !notes.isEmpty { lines.append(notes) }
        return lines
    }
}

// MARK: Merge

struct MergeSheet: View {
    let model: ContactsModel
    let keep: ContactCard
    let onDone: () -> Void
    @State private var query = ""
    @State private var other: ContactCard?
    @State private var keepsMine = true
    @State private var merging = false

    init(model: ContactsModel, keep: ContactCard, suggested: ContactCard? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.keep = keep
        self.onDone = onDone
        _other = State(initialValue: suggested)
    }

    var body: some View {
        let theme = Theme.current
        ContactsSheet(title: other == nil ? "Merge with…" : "Merge 2 cards", cancel: "Cancel", onCancel: onDone) {
            if let other {
                HeaderPill("Merge", isProminent: true) {
                    Task {
                        guard !merging else { return }
                        merging = true
                        defer { merging = false }
                        let saved = await model.merge(keep: keepsMine ? keep : other, other: keepsMine ? other : keep)
                        if saved != nil { onDone() }
                    }
                }
                .disabled(merging)
            }
        } content: {
            if let other {
                if let notice = model.notice {
                    NoticeLine(text: notice) { model.notice = nil }
                }
                Text("Everything from both is kept. Where both have a name, pick one.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                HStack(spacing: Space.s3) {
                    choice(keep, isOn: keepsMine) { keepsMine = true }
                    choice(other, isOn: !keepsMine) { keepsMine = false }
                }
                let preview = keepsMine ? ContactMerge.merge(keep: keep, other: other, at: model.now) : ContactMerge.merge(keep: other, other: keep, at: model.now)
                RowsCard {
                    ForEach(preview.phones) { FieldRow(row: .init(key: $0.label, value: $0.value)) }
                    ForEach(preview.emails) { FieldRow(row: .init(key: $0.label, value: $0.value)) }
                    ForEach(preview.addresses) { FieldRow(row: .init(key: $0.label, value: $0.oneLine)) }
                    if !preview.labels.isEmpty { FieldRow(row: .init(key: "Labels", value: preview.labels.joined(separator: " · "))) }
                    if !preview.notes.isEmpty { FieldRow(row: .init(key: "Notes", value: preview.notes)) }
                }
                Text("The other card goes to Recently deleted, so a wrong merge can be undone.")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                SearchBox("Find the other card", text: $query)
                RowsCard {
                    ForEach(ContactSearch.filter(model.live, query: query).filter { $0.id != keep.id }.prefix(40)) { card in
                        Button { other = card } label: {
                            ContactRow(card: card, summary: ContactSearch.summary(card, upcoming: nil, calendar: model.calendar))
                        }
                        .buttonStyle(SoftPress())
                    }
                }
            }
        }
    }

    private func choice(_ card: ContactCard, isOn: Bool, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Name")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                Text(card.name)
                    .font(Typeface.body.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                Text(card.handle ?? (card.origin != nil ? "From iPhone" : "Totality"))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .selectionWash(isOn, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .neumorphic(isOn ? .flat : .raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: Link to @username

struct LinkSheet: View {
    var onDraft: ((ContactCard) -> Void)? = nil
    let model: ContactsModel
    let card: ContactCard
    let onDone: () -> Void
    @State private var typed = ""
    @State private var problem: String?
    @State private var isChecking = false

    var body: some View {
        let theme = Theme.current
        ContactsSheet(title: "Link to @username", cancel: "Cancel", onCancel: onDone) {
            HeaderPill("Link", isProminent: true) { Task { await link() } }
                .disabled(isChecking || typed.trimmingCharacters(in: .whitespaces).isEmpty)
        } content: {
            Text("Link \(card.shownName)'s card to their Totality profile. Then Message, Mail and Profile reach them on Totality.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            TextField("@username", text: $typed, prompt: .prompt("@username"))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { Task { await link() } }
                .raisedField()
            if !typed.isEmpty {
                MentionPicker(query: String(typed.drop(while: { $0 == "@" })), peopleOnly: true) { mention in
                    if case .person(let handle) = mention { typed = handle }
                }
            }
            if let problem {
                Text(problem)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
            }
            Text("Totality looks up the name you type for suggestions. The link itself stays inside the encrypted card.")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func link() async {
        isChecking = true
        defer { isChecking = false }
        let result: ContactsModel.LinkResult
        if onDraft != nil { result = await model.linkedDraft(card, to: typed) }
        else { result = await model.link(card, to: typed) }
        switch result {
        case .linked(let changed):
            onDraft?(changed)
            onDone()
        case .notAHandle: problem = "A username is 3 to 24 letters, numbers or underscores."
        case .noProfile: problem = "There's no profile you can see at that username."
        case .unavailable: problem = "Profiles couldn't be checked. You may be offline. Try again."
        }
    }
}

// MARK: Share

struct ShareCardSheet: View {
    let model: ContactsModel
    let onDone: () -> Void
    @State private var next = false
    @State private var details = false
    private let share: ContactShare
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var selected: Set<ContactShareField>
    @State private var messagesDraft: ShareRequest?
    @State private var exporting = false
    @State private var saving = false
    @State private var saved = false
    @State private var problem: String?

    init(model: ContactsModel, card: ContactCard, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
        let copy = ContactShare(card)
        share = copy
        _selected = State(initialValue: copy.defaults)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if next {
                        Text(text).font(Typeface.body)
                        destinations
                        ExportWarning("vCard")
                        if saving { ProgressView("Saving to Reader…") }
                        if saved { Label("Saved to Reader", systemImage: "checkmark").font(Typeface.caption) }
                        if let problem { Text(problem).font(Typeface.caption).foregroundStyle(Theme.current.danger.color) }
                    } else {
                        GlassGroup {
                            ForEach(share.mainRows) { row in
                                if row.id != share.mainRows.first?.id { RowLine() }
                                SwitchRow(share.switchTitle(row), isOn: Binding(get: { selected.contains(row.id) }, set: { value in
                                    if value { selected.insert(row.id) } else { selected.remove(row.id) }
                                    saved = false
                                }))
                            }
                        }
                        Text(selected.contains(.notes) ? "Your private notes are included." : "Your notes are never included unless you select them in More.")
                            .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                        if details {
                            GlassGroup {
                                ForEach(share.rows.filter { !share.mainRows.map(\.id).contains($0.id) }) { row in field(row) }
                            }
                        }
                        if text.isEmpty { Text("Choose at least one field.").font(Typeface.caption) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !next {
                HeaderPill("Next", isProminent: true, expands: true) { next = true }.disabled(text.isEmpty)
            }
        }
        .padding(Space.s4)
        .sheetHeader("Share \(share.card.shortName)’s card", onClose: {
            if next { next = false } else { onDone() }
        }) {
            if !next {
                HeaderMenu("More", systemImage: "ellipsis") {
                    Button("Name, labels and private notes") { details.toggle() }
                }
            }
        }
        .presentationDetents([.fraction(0.53), .large])
        .presentationDragIndicator(.visible)
        .chatShareSheet(item: $messagesDraft, asDraft: true)
        .savesFile(isPresented: $exporting, exporting ? SavedFile(share.vCard(selected: selected)) : nil,
                   named: share.filename(selected: selected), type: .vCard)
    }

    private var text: String { share.text(selected: selected) }

    private var destinations: some View {
        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: Space.s2) {
            HeaderPill("Messages draft…", isProminent: true, expands: true) {
                messagesDraft = ShareRequest(
                    module: .contacts, kind: .contact, title: "", summary: text,
                    disclosure: "Only the contact fields you selected are included."
                )
            }
            .disabled(chatSharePresenter == nil)
            HeaderPill("Mail draft…", expands: true) {
                model.onMailContactCopy?(text)
                onDone()
            }
            .disabled(model.onMailContactCopy == nil)
            HeaderPill("Save to Reader", expands: true) { Task { await saveToReader() } }
                .disabled(model.contactCopyReceiver == nil || saved)
            HeaderPill("Export vCard…", expands: true) {
                problem = nil
                exporting = true
            }
        }
        .disabled(text.isEmpty || saving)
    }

    private func field(_ row: ContactShare.Row) -> some View {
        let checked = selected.contains(row.id)
        let detail = if row.id == .labels, !checked { "Off by default" }
            else if row.id == .notes, !checked { "Private · off by default" }
            else { row.value }
        return Button {
            withMotion(Motion.snappy) {
                if checked { selected.remove(row.id) } else { selected.insert(row.id) }
                saved = false
            }
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(Theme.current.accent.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(row.label).font(Typeface.callout).foregroundStyle(Theme.current.textPrimary.color)
                    Text(detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(checked ? .isSelected : [])
        .disabled(saving || row.value.isEmpty)
    }

    private func saveToReader() async {
        guard let receiver = model.contactCopyReceiver, !saving, !saved, !text.isEmpty else { return }
        saving = true
        problem = nil
        defer { saving = false }
        do {
            _ = try await receiver.receive(noteTitled: share.title(selected: selected), body: text)
            saved = true
        } catch {
            problem = "The selected details couldn’t be saved to Reader. Try again."
        }
    }
}
