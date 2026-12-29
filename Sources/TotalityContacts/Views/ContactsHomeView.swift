import SwiftUI
import TotalityCore
import TotalityUI

/// People: Contacts' screen, as on the glass canvas (artboards Contacts and ContactsEmpty), with Recent
/// calls under the search box (owner, 2026-12-04: Contacts and Calls in one module, Contacts' layout).
/// Home and New in the header, the search box, calls, favourites, the next birthday, the labels, then
/// everyone under letters.
public struct ContactsHomeView: View {
    @Bindable private var model: ContactsModel
    private let onClose: (() -> Void)?
    @State private var opened: ContactCard?
    @State private var undoDeleted: ContactCard?
    @State private var mergingPair: ContactEditing?
    @State private var editing: ContactEditing?
    @State private var showsSearch = false
    @State private var showsDeleted = false
    @State private var showsSettings = false
    @State private var importing: [DeviceContact]?
    @State private var showsPicker = false

    public init(model: ContactsModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            RefreshStatusLine(model.refresher)
            content
        }
        .background(Backdrop())
        .edgeSwipeBack(onClose)
        .onHomeShortcut(.addPerson, ready: model.phase == .ready) { editing = ContactEditing(card: nil) }
        .task {
            if model.phase == .loading { await model.load() }
            if let card = model.takeRequest() { opened = card }
        }
        .onChange(of: model.requestedCard) {
            if let card = model.takeRequest() { opened = card }
        }
        .sheet(item: $mergingPair) { pair in
            if let card = pair.card {
                MergeSheet(model: model, keep: card) { mergingPair = nil }
            }
        }
        .sheet(item: $opened) { card in
            ContactCardView(model: model, id: card.id) { opened = nil }
        }
        .sheet(item: $editing) { editing in
            ContactEditor(model: model, original: editing.card) { saved in
                self.editing = nil
                if let saved, editing.card == nil { opened = saved }
            }
        }
        .sheet(isPresented: $showsSearch) {
            ContactSearchSheet(model: model) { card in
                showsSearch = false
                if let card { opened = card }
            }
        }
        .sheet(isPresented: $showsDeleted) {
            RecentlyDeletedSheet(model: model) { showsDeleted = false }
        }
        .sheet(isPresented: $showsSettings) {
            ContactsSettingsSheet(model: model) { showsSettings = false }
        }
        .sheet(item: Binding(get: { importing.map(ImportChoice.init) }, set: { if $0 == nil { importing = nil } })) { choice in
            ImportSheet(model: model, contacts: choice.contacts) { importing = nil }
        }
        .devicePicker(isPresented: $showsPicker) { Task { await chooseFromPhone(afterPicker: true) } }
    }

    struct ImportChoice: Identifiable {
        let contacts: [DeviceContact]
        var id: Int { contacts.count }
    }

    /// The canvas header: back, "People" centred, and two actions (Ask joins the More menu once
    /// there are contacts, so the title stays centred).
    private var header: some View {
        let ask = AIAskContext(module: .contacts)
        return ModuleHeader("People", onBack: onClose) {
            if model.phase == .ready, !model.isEmpty {
                HeaderMenu("More", systemImage: "ellipsis") {
                    AskTotalityMenuButton(context: ask)
                    Divider()
                    Button("Choose from iPhone Contacts", systemImage: "iphone") { Task { await chooseFromPhone() } }
                    Button("Recently deleted", systemImage: "trash") { showsDeleted = true }
                    Button("Contacts settings", systemImage: "slider.horizontal.3") { showsSettings = true }
                }
                HeaderButton("New contact", systemImage: "plus") { editing = ContactEditing(card: nil) }
            } else {
                AskTotalityButton(context: ask)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            SkeletonList(rows: 6)
                .statePage()
        case .failed:
            ContactsMessage(
                systemImage: "lock.slash", title: "Contacts can't open",
                detail: "Your contacts couldn't be read on this device. Your other content isn't affected."
            )
        case .ready:
            if model.isEmpty {
                ScrollView {
                    emptyState
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s4)
                        .padding(.bottom, Space.s6)
                }
                .pullsToRefresh(with: model.refresher)
            } else {
                contactList
                    .pullsToRefresh(with: model.refresher)
            }
        }
    }

    // MARK: The list

    private var contactList: some View {
        let sections = model.sections
        return List {
            VStack(alignment: .leading, spacing: Space.s4) { listOverview }
                .listRowInsets(EdgeInsets(top: Space.s4, leading: Space.s4, bottom: Space.s4, trailing: Space.s4))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                SectionLetter(text: section.letter)
                    .padding(.top, sectionIndex == 0 ? 0 : Space.s2)
                    .accessibilityLabel("Section \(section.letter)")
                    .glassGroupRow(sectionIndex == 0 ? .first : .middle)

                ForEach(Array(section.cards.enumerated()), id: \.element.id) { cardIndex, card in
                    contactRow(card)
                        .glassGroupRow(sectionIndex == sections.count - 1 && cardIndex == section.cards.count - 1 ? .last : .middle)
                }
            }

            PrivacyLine()
                .listRowInsets(EdgeInsets(top: Space.s4, leading: Space.s4, bottom: Space.s6, trailing: Space.s4))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
    }

    @ViewBuilder
    private var listOverview: some View {
        let theme = Theme.current
        SearchBoxButton { showsSearch = true }
        if model.label == nil { RecentCallsCard(model: model, onSeeAll: model.onSeeAllCalls) }
        if let undo = undoDeleted {
            HStack(spacing: Space.s3) {
                Text("Deleted \(undo.shownName)")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                HeaderPill("Undo", isProminent: true) {
                    let restoreCard = undo
                    undoDeleted = nil
                    Task { await model.restore(restoreCard) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .itemCard()
        }
        if model.label == nil, let duplicate = model.duplicatePairs.first {
            HStack(spacing: Space.s3) {
                Image(systemName: "person.2")
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                Text("\(duplicate.keep.shownName) is here twice")
                    .font(Typeface.tileRow.weight(.medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                HeaderPill("Merge") {
                    mergingPair = ContactEditing(card: duplicate.keep)
                }
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
        if let label = model.label {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Text(label)
                    .font(Typeface.display)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text("\(model.shown.count)")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: 0)
                if !model.groupAddresses.isEmpty {
                    HeaderPill("Mail all \(model.groupAddresses.count)", isProminent: true) {
                        model.onMail?(Array(model.groupAddresses.prefix(ContactsModel.mailLimit)))
                    }
                    .disabled(model.onMail == nil)
                }
            }
        }
        if let progress = model.progress {
            ImportProgress(progress: progress)
        }
        if let notice = model.notice {
            NoticeLine(text: notice) { model.notice = nil }
        }
        if model.label == nil, !model.favourites.isEmpty {
            FavouritesRow(cards: Array(model.favourites.prefix(8))) { opened = $0 }
        }
        if model.label == nil, let next = model.upcoming.first, next.daysAway <= 14 {
            Button { opened = next.card } label: { BirthdayBanner(upcoming: next, calendar: model.calendar) }
                .buttonStyle(SoftPress())
        }
        if !model.labels.isEmpty {
            LabelPills(labels: model.labels, selection: $model.label)
        }
        if let label = model.label, model.groupAddresses.count > ContactsModel.mailLimit {
            Text("\(label) has \(model.groupAddresses.count) addresses. Mail writes to the first \(ContactsModel.mailLimit) at once.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        if model.unreadable > 0 {
            Label("\(model.unreadable) \(model.unreadable == 1 ? "card" : "cards") couldn't be opened on this device. \(model.unreadable == 1 ? "It's" : "They're") kept.", systemImage: "exclamationmark.triangle")
                .labelStyle(.snug)
                .font(Typeface.caption)
                .foregroundStyle(theme.danger.color)
        }
    }

    private func contactRow(_ card: ContactCard) -> some View {
        let theme = Theme.current
        return Button { opened = card } label: {
            ContactRow(card: card, summary: ContactSearch.summary(card, upcoming: model.upcoming(for: card), calendar: model.calendar))
        }
        .buttonStyle(SoftPress())
        .contextMenu { rowMenu(card) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if let handle = card.username, let message = model.onMessage {
                Button("Message", systemImage: "message") { message(handle) }
                    .tint(theme.accent.color)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Delete", systemImage: "trash", role: .destructive) {
                Haptics.play(.toggle)
                Task {
                    guard let current = model.card(card.id), !current.isDeleted else { return }
                    await model.delete(current)
                    undoDeleted = current
                }
            }
            .tint(theme.danger.color)
        }
    }

    @ViewBuilder
    private func rowMenu(_ card: ContactCard) -> some View {
        if let handle = card.username, let message = model.onMessage {
            Button("Message", systemImage: "message") { message(handle) }
        }
        Button(card.isFavourite ? "Remove from Favorites" : "Add to Favorites", systemImage: card.isFavourite ? "star.slash" : "star") {
            Task { await model.toggleFavourite(card) }
        }
        Button("Edit", systemImage: "pencil") { editing = ContactEditing(card: card) }
        Button("Delete", systemImage: "trash", role: .destructive) {
            Task {
                await model.delete(card)
                undoDeleted = card
            }
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        let theme = Theme.current
        return VStack(spacing: Metric.tileGap) {
            EmptyCard(
                "No contacts yet", systemImage: "person.crop.circle.badge.plus"
            ) {
                if model.device != nil, model.deviceAccess != .denied {
                    HeaderPill("Import contacts", isProminent: true) {
                        Task { await chooseFromPhone() }
                    }
                }
                HeaderPill("Add contact") { editing = ContactEditing(card: nil) }
            }
            RecentCallsCard(model: model)
            if let notice = model.notice {
                NoticeLine(text: notice) { model.notice = nil }
            }
            if let progress = model.progress {
                ImportProgress(progress: progress)
            }
            if model.deviceAccess == .denied, model.device != nil {
                Text("Totality can't see your iPhone contacts. You can still add contacts here, or allow access in Settings.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                OpenSettingsButton()
            }
            HStack(alignment: .top, spacing: Space.s3) {
                Image(systemName: "lock")
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
                Text("You pick which contacts Totality can see. They're encrypted on this iPhone before they sync. Totality never uploads your address book or checks it against other people on Totality.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .itemCard()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: iPhone Contacts

    /// Asks for access the first time, then lists what can be copied. With limited access the system
    /// picker adds more first, without asking for everything (section 4).
    private func chooseFromPhone(afterPicker: Bool = false) async {
        let access = await model.askForDeviceAccess()
        switch access {
        case .denied, .notAsked:
            model.notice = "Totality can't see your iPhone contacts. You can still add contacts here, or allow access in Settings."
        case .limited where !afterPicker && DevicePicker.isAvailable:
            showsPicker = true
        case .limited, .full:
            let waiting = await model.notYetCopied()
            if waiting.isEmpty {
                model.notice = access == .limited
                    ? "Every contact you've shared with Totality is already here. Choose from iPhone Contacts again to share more."
                    : "Every contact on this iPhone is already here."
            } else {
                importing = waiting
            }
        }
    }
}

/// A new card, or one being edited.
struct ContactEditing: Identifiable {
    let card: ContactCard?
    var id: UUID { card?.id ?? Self.new }
    private static let new = UUID()
}
