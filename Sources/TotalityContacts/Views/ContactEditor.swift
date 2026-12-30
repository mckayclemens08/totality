import SwiftUI
import TotalityCore
import TotalityUI

/// Making or editing a card. Every text box is the raised field; nothing saves until Save.
struct ContactEditor: View {
    let model: ContactsModel
    let original: ContactCard?
    let onDone: (ContactCard?) -> Void
    private let isSuggested: Bool
    @State private var initialCard: ContactCard
    @State private var confirmingDiscard = false
    @State private var card: ContactCard
    @State private var hasBirthday: Bool
    @State private var birthdayDate: Date
    @State private var knowsYear: Bool
    @State private var newLabel = ""
    @State private var expanded = false
    @State private var editingBirthday = false
    @State private var linking = false
    @State private var choosingPhoto = false
    @State private var isSaving = false
    @State private var matchedIdentity: ContactIdentity?
    @State private var matches: [ContactCard] = []
    @State private var acknowledged: Set<UUID> = []
    @State private var matchError = false
    @State private var saveError: String?
    @State private var retry = 0
    @State private var openMatch: ContactCard?
    @State private var showsBothNames: Bool

    init(model: ContactsModel, original: ContactCard?, seed: ContactSeed? = nil, onDone: @escaping (ContactCard?) -> Void) {
        self.model = model
        self.original = original
        self.onDone = onDone
        isSuggested = seed != nil
        let start = if let seed {
            Self.prefilled(seed, at: model.now)
        } else {
            original ?? ContactCard(phones: [.init(label: "Mobile", value: "")], createdAt: model.now)
        }
        _expanded = State(initialValue: seed != nil)
        _initialCard = State(initialValue: start)
        _card = State(initialValue: start)
        _showsBothNames = State(initialValue: !start.fitsOneNameField)
        _hasBirthday = State(initialValue: start.birthday != nil)
        _knowsYear = State(initialValue: start.birthday?.year != nil)
        let birthday = start.birthday.flatMap { Birthdays.date(of: $0, in: $0.year ?? 2000, calendar: model.calendar) }
        _birthdayDate = State(initialValue: birthday ?? model.calendar.date(from: DateComponents(year: 2000, month: 1, day: 1)) ?? Date())
    }

    var body: some View {
        let theme = Theme.current
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if original == nil { duplicateCheck }
                    else if let saveError { Text(saveError).foregroundStyle(theme.danger.color) }
                    photo
                    if expanded {
                        section("Name") {
                            field("First name", text: $card.givenName)
                            field("Last name", text: $card.familyName)
                            field("Nickname", text: $card.nickname)
                            field("Company", text: $card.company)
                        }
                        phoneFields
                    } else {
                        section("Name") {
                            if showsBothNames {
                                field("First name", text: $card.givenName)
                                field("Last name", text: $card.familyName)
                            } else {
                                field("Name", text: Binding(get: { card.fullNameInput }, set: {
                                    if !card.setFullName($0, over: initialCard) { showsBothNames = true }
                                }))
                            }
                        }
                        ForEach($card.phones) { $phone in
                            section(phone.label.isEmpty ? "Phone" : phone.label) {
                                TextField("Phone number", text: $phone.value)
                                    #if os(iOS)
                                    .keyboardType(.phonePad)
                                    #endif
                                    .raisedField()
                            }
                        }
                    }
                    birthdayFields
                    moreFields
                    if expanded { details }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(original == nil ? "New contact" : "Edit", close: "Back", isCloseDisabled: isSaving, onClose: {
                if hasChanges { confirmingDiscard = true }
                else { onDone(nil) }
            }) {
                HeaderButton("Save", systemImage: "checkmark") { Task { await save() } }
                    .disabled(isSaving || isBlank || !duplicateCheckPassed)
            }
            .photoChooser(isPresented: $choosingPhoto) { media in
                if case .photo(let data, _)? = media.first, let safe = SafeAvatar.prepare(data) {
                    card.photo = safe
                } else {
                    saveError = "That photo couldn’t be used. Try a JPEG or PNG."
                }
            }
        }
        .tint(theme.accent.color)
        .interactiveDismissDisabled(hasChanges || isSaving)
        .confirmationDialog("Discard changes to this contact?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { onDone(nil) }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: MatchLookup(identity: identity, retry: retry)) { if original == nil { await checkMatches() } }
        .sheet(isPresented: $linking) {
            LinkSheet(onDraft: { card.username = $0.username }, model: model, card: card) { linking = false }
        }
        .contactPage(item: $openMatch) { card in
            ContactCardView(model: model, id: card.id) { openMatch = nil }
        }
    }

    private struct MatchLookup: Equatable {
        let identity: ContactIdentity
        let retry: Int
    }

    private var identity: ContactIdentity { ContactIdentity(card) }

    private var duplicateCheckPassed: Bool {
        original != nil || (matchedIdentity == identity && Set(matches.map(\.id)).isSubset(of: acknowledged))
    }

    static func prefilled(_ seed: ContactSeed, at date: Date) -> ContactCard {
        let words = seed.name.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1)
        return ContactCard(
            givenName: words.first.map(String.init) ?? "", familyName: words.dropFirst().first.map(String.init) ?? "",
            emails: seed.email.map { [.init(label: "Email", value: $0)] } ?? [],
            username: seed.username.flatMap(ContactCard.normalizedHandle), createdAt: date
        )
    }

    @ViewBuilder private var duplicateCheck: some View {
        if let saveError {
            Text(saveError).font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
        }
        if matchError {
            Text("Couldn’t check Contacts for matches.").font(Typeface.caption)
            TileButton("Try again", systemImage: "arrow.clockwise") { retry += 1 }
        } else if matchedIdentity != identity {
            ProgressView("Checking Contacts…")
        } else if !matches.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Possible match in Contacts").font(Typeface.headline)
                ForEach(matches) { match in
                    let detail = identity.matchingDetail(ContactIdentity(match)).map { " already has \($0)." } ?? " may be the same person."
                    Text("“\(match.shownName)”\(detail)").font(Typeface.caption)
                    if match.id == matches.last?.id {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Space.s2) { duplicateActions(match) }
                            VStack(alignment: .leading, spacing: Space.s2) { duplicateActions(match) }
                        }
                    } else {
                        openExistingAction(match)
                    }
                }
            }
            .foregroundStyle(Theme.current.textPrimary.color)
            .padding(Space.s4)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
        }
    }

    @ViewBuilder private func duplicateActions(_ match: ContactCard) -> some View {
        openExistingAction(match)
        HeaderPill("Create separate") {
            acknowledged = Set(matches.map(\.id))
        }
        .disabled(duplicateCheckPassed)
    }

    private func openExistingAction(_ match: ContactCard) -> some View {
        HeaderPill("Open existing", isProminent: true) {
            Task { await openExisting(match) }
        }
        .accessibilityLabel("Open existing contact \(match.shownName)")
    }

    private func checkMatches() async {
        let checked = identity
        matchedIdentity = nil
        matchError = false
        acknowledged = []
        do {
            if !isSuggested { try await Task.sleep(for: Motion.typingPause) }
            try Task.checkCancellation()
            let found = try await model.possibleMatches(checked)
            guard !Task.isCancelled, identity == checked else { return }
            matches = found
            matchedIdentity = checked
        } catch {
            if !Task.isCancelled { matchError = true }
        }
    }

    private func openExisting(_ match: ContactCard) async {
        do {
            try await model.refreshSuggestedMatch(match.id)
            openMatch = match
        } catch {
            saveError = "That contact is no longer available."
            retry += 1
        }
    }

    private var isBlank: Bool {
        let tidy = card.tidied()
        return [tidy.givenName, tidy.familyName, tidy.nickname, tidy.company].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            && tidy.phones.isEmpty && tidy.emails.isEmpty
    }

    private var photo: some View {
        Menu {
            Button(card.photo == nil ? "Add photo" : "Change photo", systemImage: "photo") { choosingPhoto = true }
            if card.photo != nil {
                Button("Remove photo", systemImage: "xmark", role: .destructive) { card.photo = nil }
            }
        } label: {
            ContactFace(model: model, card: card, diameter: Space.s8 + Space.s6 - Space.s1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Contact photo")
    }

    @ViewBuilder private var birthdayFields: some View {
        let theme = Theme.current
        if !editingBirthday && !expanded {
            section("Birthday") {
                Button {
                    editingBirthday = true
                    if !hasBirthday { hasBirthday = true }
                } label: {
                    Text(editedCard.birthday.map { Birthdays.shown($0, in: model.calendar) } ?? "Add a birthday")
                        .frame(maxWidth: .infinity, alignment: .leading).raisedField()
                }
                .buttonStyle(SoftPress())
            }
        } else {
            section("Birthday") {
                GlassGroup {
                    VStack(spacing: Space.s3) {
                        Toggle("Add a birthday", isOn: Binding(
                            get: { hasBirthday },
                            set: { value in withMotion(Motion.snappy) { hasBirthday = value } }
                        ))
                        if hasBirthday {
                            DateTimeField("Day", selection: $birthdayDate, displayedComponents: .date).showingYear(knowsYear)
                            Toggle("I know the year", isOn: Binding(
                                get: { knowsYear },
                                set: { value in
                                    knowsYear = value
                                    // Without a year, 29 February has to be on offer.
                                    if !value { birthdayDate = Birthdays.withoutYear(birthdayDate, calendar: model.calendar) }
                                }
                            ))
                        }
                    }
                    .tint(theme.accent.color)
                    .padding(.vertical, Space.s1)
                }
            }
        }
    }

    private var moreFields: some View {
        RowsCard {
            Menu {
                addPhoneChoices
                Menu("Add email", systemImage: "envelope") {
                    ForEach(["Home", "Work", "Other"], id: \.self) { kind in
                        Button(kind) {
                            card.emails.append(.init(label: kind, value: ""))
                            expanded = true
                        }
                    }
                }
                Button("Add address", systemImage: "house") {
                    card.addresses.append(.init())
                    expanded = true
                }
                Button(expanded ? "Show fewer fields" : "Edit all fields, notes and labels", systemImage: "square.and.pencil") {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: Space.s3) {
                    Image(systemName: "plus")
                    Text("Add phone, email or address")
                    Spacer()
                }
                .frame(minHeight: Space.s7)
                .contentShape(Rectangle())
            }
            Divider()
            Button { linking = true } label: {
                HStack {
                    Text("Totality username")
                    Spacer()
                    Text(card.handle ?? "Link").font(Typeface.homeMusicArtist)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .frame(minHeight: Space.s7)
                .contentShape(Rectangle())
            }
            .contextMenu {
                if card.username != nil { Button("Unlink profile") { card.username = nil } }
            }
        }
        .font(Typeface.callout.weight(.semibold))
    }

    private var addPhoneChoices: some View {
        Menu("Add phone", systemImage: "phone") {
            ForEach(["Mobile", "Home", "Work", "Other"], id: \.self) { kind in
                Button(kind) {
                    card.phones.append(.init(label: kind, value: ""))
                    expanded = true
                }
            }
        }
    }

    @ViewBuilder private var details: some View {
        let theme = Theme.current
        section("Email") {
            ForEach($card.emails) { $email in
                labelled($email.label, value: $email.value, prompt: "Email address", kind: .email) {
                    card.emails.removeAll { $0.id == email.id }
                }
            }
            TileButton("Add email", systemImage: "plus") { card.emails.append(.init(label: "Email", value: "")) }
        }
        section("Address") {
            ForEach($card.addresses) { $place in
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s2) {
                        TextField("Label", text: $place.label, prompt: .prompt("Label")).raisedField()
                        removeButton { card.addresses.removeAll { $0.id == place.id } }
                    }
                    TextField("Street", text: $place.street, prompt: .prompt("Street"), axis: .vertical).raisedField()
                    TextField("City", text: $place.city, prompt: .prompt("City")).raisedField()
                    HStack(spacing: Space.s2) {
                        TextField("State", text: $place.region, prompt: .prompt("State")).raisedField()
                        TextField("Postcode", text: $place.postcode, prompt: .prompt("Postcode")).raisedField()
                    }
                    TextField("Country", text: $place.country, prompt: .prompt("Country")).raisedField()
                }
            }
            TileButton("Add address", systemImage: "plus") { card.addresses.append(.init()) }
        }
        section("Labels") {
            if !card.labels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(card.labels, id: \.self) { label in
                            FilterPill("\(label)  ✕", isSelected: true) { card.labels.removeAll { $0 == label } }
                                .accessibilityLabel("Remove label \(label)")
                        }
                    }
                    .padding(Space.s2)
                }
            }
            let unused = model.labels.filter { label in !card.labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame } }
            if !unused.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(unused, id: \.self) { label in
                            FilterPill(label, isSelected: false) { card.labels.append(label) }
                        }
                    }
                    .padding(Space.s2)
                }
            }
            HStack(spacing: Space.s2) {
                TextField("New label, such as Family", text: $newLabel, prompt: .prompt("New label, such as Family"))
                    .onSubmit(addLabel)
                    .raisedField()
                TileButton("Add", systemImage: "tag") { addLabel() }
                    .disabled(newLabel.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        section("Notes") {
            TextField("Your notes, such as what you talked about", text: $card.notes, prompt: .prompt("Your notes, such as what you talked about"), axis: .vertical)
                .lineLimit(3...10)
                .raisedField(.block)
            Text(isSuggested ? "Saved in Totality’s encrypted Contacts. Never written to iPhone Contacts."
                 : "Notes stay in Totality. They're never written to iPhone Contacts.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private var phoneFields: some View {
        section("Phone") {
            ForEach($card.phones) { $phone in
                labelled($phone.label, value: $phone.value, prompt: "Phone number", kind: .phone) {
                    card.phones.removeAll { $0.id == phone.id }
                }
            }
            addPhoneChoices
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(Typeface.homeMusicArtist).foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text, prompt: .prompt(prompt)).raisedField()
    }

    enum Kind { case phone, email }

    private func labelled(_ label: Binding<String>, value: Binding<String>, prompt: String, kind: Kind, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: Space.s2) {
            TextField("Label", text: label, prompt: .prompt("Label"))
                .frame(width: Space.s8 + Space.s5)
                .raisedField()
            TextField(prompt, text: value, prompt: .prompt(prompt))
                #if os(iOS)
                .keyboardType(kind == .phone ? .phonePad : .emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .raisedField()
            removeButton(onRemove)
        }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus")
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(Theme.current.danger.color)
                .fixedIcon()
                .frame(width: Space.s6 + Space.s1, height: Space.s6 + Space.s1)
                .neumorphic(.subtle, in: Circle())
        }
        .buttonStyle(TextPress())
        .accessibilityLabel("Remove")
    }

    private func addLabel() {
        let label = newLabel.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return }
        if !card.labels.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) { card.labels.append(label) }
        newLabel = ""
    }

    private var hasChanges: Bool { editedCard != initialCard || !newLabel.isEmpty }

    private var editedCard: ContactCard {
        var edited = card
        if hasBirthday {
            let parts = model.calendar.dateComponents([.year, .month, .day], from: birthdayDate)
            if let month = parts.month, let day = parts.day {
                edited.birthday = .init(month: month, day: day, year: knowsYear ? parts.year : nil)
            }
        } else {
            edited.birthday = nil
        }
        return edited
    }

    private func save() async {
        guard !isSaving, !isBlank, duplicateCheckPassed else { return }
        isSaving = true
        defer { isSaving = false }
        addLabel()
        let edited = editedCard
        if original == nil {
            do {
                let saved = try await model.saveSuggested(edited, acknowledged: acknowledged)
                onDone(saved)
            } catch ContactVaultError.possibleDuplicates {
                retry += 1
            } catch {
                saveError = "That card couldn’t be saved. Try again."
            }
        } else if let saved = await model.save(edited, over: original) {
            onDone(saved)
        } else {
            saveError = "That card couldn’t be saved. Try again."
        }
    }
}

extension ContactCard {
    var fullNameInput: String {
        get { [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ") }
        set { splitName(newValue) }
    }

    /// Whether one box says where the first name ends: splitting at the first space gives these names back.
    var fitsOneNameField: Bool {
        var again = self
        again.splitName(fullNameInput)
        return again.givenName == givenName && again.familyName == familyName
    }

    /// The one Name box. A card that already had both names keeps where they were split for as long as the
    /// text still fits it. False when it can't be told, so the editor shows both boxes.
    mutating func setFullName(_ text: String, over original: ContactCard) -> Bool {
        // A field reporting what it already shows changes nothing.
        guard text != fullNameInput else { return true }
        let given = original.givenName, family = original.familyName
        if text == original.fullNameInput {
            (givenName, familyName) = (given, family)
        } else if !given.isEmpty, !family.isEmpty, text.hasSuffix(" " + family) {
            (givenName, familyName) = (String(text.dropLast(family.count + 1)), family)
        } else if !given.isEmpty, !family.isEmpty, text.hasPrefix(given + " ") {
            (givenName, familyName) = (given, String(text.dropFirst(given.count + 1)))
        } else {
            splitName(text)
            return original.fullNameInput.isEmpty || text.split(separator: " ").count <= 2
        }
        return true
    }

    private mutating func splitName(_ text: String) {
        let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        givenName = parts.first.map(String.init) ?? ""
        familyName = parts.dropFirst().first.map(String.init) ?? ""
        // Keep the trailing space while the family name is being entered.
        if parts.count == 2 && familyName.isEmpty { givenName += " " }
    }
}

public struct SuggestedContactEditor: View {
    let model: ContactsModel
    let seed: ContactSeed
    @Environment(\.dismiss) private var dismiss

    public init(model: ContactsModel, seed: ContactSeed) {
        self.model = model
        self.seed = seed
    }

    public var body: some View {
        ContactEditor(model: model, original: nil, seed: seed) { _ in dismiss() }
    }
}
