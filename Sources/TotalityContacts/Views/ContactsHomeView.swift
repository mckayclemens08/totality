import SwiftUI
import TotalityCore
import TotalityUI

/// People groups favorites first and keeps recent calls below the address book.
public struct ContactsHomeView: View {
    @Bindable private var model: ContactsModel
    private let onClose: (() -> Void)?
    @State private var opened: ContactCard?
    @State private var mergingPair: SuggestedMerge?

    private struct SuggestedMerge: Identifiable {
        let keep: ContactCard
        let other: ContactCard
        var id: UUID { keep.id }
    }
    @State private var editing: ContactEditing?
    @State private var showsSearch = false
    @State private var showsDeleted = false
    @Environment(\.isOffline) private var isOffline
    @State private var importAfterSettings = false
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
            if !model.refreshFailed && !isOffline { RefreshStatusLine(model.refresher) }
            content
        }
        .background(Backdrop())
        .overlay(alignment: .bottom) {
            if let gone = model.justDeleted {
                UndoBar("Deleted \(gone.card.shownName)", until: gone.until) { Task { await model.undoDelete() } }
                    .padding(Space.s4)
                    .transition(.opacity)
            }
        }
        .motion(Motion.snappy, value: model.justDeleted)
        .edgeSwipeBack(onClose)
        .onHomeShortcut(.addPerson, ready: model.phase == .ready) { editing = ContactEditing(card: nil) }
        .task {
            #if DEBUG
            switch model.takePeoplePage() {
            case .person(let card): opened = card
            case .edit(let card): editing = ContactEditing(card: card)
            case .settings: showsSettings = true
            case nil: break
            }
            #endif
            if model.phase == .loading { await model.load() }
            if let card = model.takeRequest() { opened = card }
        }
        .onChange(of: model.requestedCard) {
            if let card = model.takeRequest() { opened = card }
        }
        .sheet(item: $mergingPair) { pair in
            MergeSheet(model: model, keep: pair.keep, suggested: pair.other) { mergingPair = nil }
        }
        .contactPage(item: $opened) { card in
            ContactCardView(model: model, id: card.id) { opened = nil }
        }
        .contactPage(item: $editing) { editing in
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
        .sheet(isPresented: $showsSettings, onDismiss: {
            if importAfterSettings {
                importAfterSettings = false
                Task { await chooseFromPhone() }
            }
        }) {
            ContactsSettingsSheet(model: model, onImport: {
                importAfterSettings = true
                showsSettings = false
            }) { showsSettings = false }
        }
        .sheet(item: Binding(get: { importing.map(ImportChoice.init) }, set: { if $0 == nil { importing = nil } })) { choice in
            ImportSheet(model: model, contacts: choice.contacts) { importing = nil }
        }
        .sheet(isPresented: Binding(get: { !model.fileCards.isEmpty }, set: { if !$0 { model.dropFileCards() } })) {
            ContactFileSheet(model: model)
        }
        .devicePicker(isPresented: $showsPicker) { Task { await chooseFromPhone(afterPicker: true) } }
    }

    struct ImportChoice: Identifiable {
        let contacts: [DeviceContact]
        var id: Int { contacts.count }
    }

    /// Large left-aligned serif title matching `people-light.jpg`, with `+` then `...`.
    private var header: some View {
        let ask = AIAskContext(module: .contacts)
        return HStack(spacing: Space.s2) {
            Text("People")
                .font(Typeface.display)
                .foregroundStyle(Theme.current.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if model.phase == .ready {
                HeaderButton("New contact", systemImage: "plus") { editing = ContactEditing(card: nil) }
                HeaderMenu("More", systemImage: "ellipsis") {
                    AskTotalityMenuButton(context: ask)
                    Divider()
                    Button("Choose from iPhone Contacts", systemImage: "iphone") { Task { await chooseFromPhone() } }
                    if let seeAll = model.onSeeAllCalls {
                        Button("Calls", systemImage: "phone", action: seeAll)
                    }
                    Button("Recently deleted", systemImage: "trash") { showsDeleted = true }
                    Button("Contacts settings", systemImage: "slider.horizontal.3") { showsSettings = true }
                    Menu("About your contacts", systemImage: "lock") {
                        PrivacyLine()
                        Text("You pick which contacts Totality can see. They’re encrypted on this iPhone before they sync.")
                    }
                    if let onClose { Button("Home", systemImage: "house", action: onClose) }
                }
            } else {
                if let onClose { HeaderButton("Home", systemImage: "house", action: onClose) }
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
            ScrollView {
                ProblemCard("Contacts can’t open", systemImage: "lock.slash",
                            detail: "Your contacts couldn’t be read on this device. Your other content isn’t affected.") {
                    HeaderPill("Try again", isProminent: true) { Task { await model.load() } }
                }
                .padding(Space.s4)
            }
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
        let groups = model.listGroups
        return List {
            VStack(alignment: .leading, spacing: Metric.tileGap) { listOverview }
                .listRowInsets(EdgeInsets(top: Space.s4, leading: Space.s4, bottom: Space.s4, trailing: Space.s4))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            peopleRows(groups.favorites)
            if model.label == nil, !groups.everyone.isEmpty {
                Text("Everyone")
                    .font(Typeface.caption.weight(.medium))
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(EdgeInsets(top: Space.s4, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            peopleRows(groups.everyone)
            if model.label == nil, !model.calls.isEmpty {
                RecentCallsCard(model: model, onSeeAll: model.onSeeAllCalls)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Space.s8 * 2, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 0)
    }

    @ViewBuilder
    private var listOverview: some View {
        let theme = Theme.current
        if isOffline { OfflineLine() }
        if model.refreshFailed {
            FailedRefreshCard { Task { await model.load() } }
        }
        SearchBoxButton("Name, number or address") { showsSearch = true }
        if model.label == nil, let next = model.upcoming.first, next.daysAway <= 14 {
            Button { opened = next.card } label: { BirthdayBanner(upcoming: next, detail: model.birthdayLine(next)) }
                .buttonStyle(SoftPress())
        }
        if model.label == nil, let duplicate = model.duplicatePairs.first {
            HStack(spacing: Space.s3) {
                Image(systemName: "person.2")
                    .foregroundStyle(theme.gold.color)
                    .accessibilityHidden(true)
                Text("\(duplicate.keep.shownName) is here twice")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HeaderPill("Merge") {
                    mergingPair = SuggestedMerge(keep: duplicate.keep, other: duplicate.other)
                }
            }
            .padding(.vertical, Space.s3)
            .padding(.horizontal, Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
        if !model.labels.isEmpty || !model.favourites.isEmpty || model.label != nil {
            LabelPills(labels: model.labels, hasFavorites: !model.favourites.isEmpty, selection: $model.label)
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

    private func peopleRows(_ cards: [ContactCard]) -> some View {
        ForEach(cards) { card in
            contactRow(card).glassGroupRow(GlassGroupPosition(card, in: cards))
        }
    }

    private func contactRow(_ card: ContactCard) -> some View {
        let theme = Theme.current
        return Button { opened = card } label: {
            ContactRow(card: card, summary: (card.labels.isEmpty ? (card.handle ?? card.company) : card.labels.joined(separator: ", "), false))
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
            Task { await model.delete(card) }
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        let theme = Theme.current
        return VStack(spacing: Metric.tileGap) {
            EmptyCard("No one here yet", systemImage: "person.crop.circle", verticalPadding: Space.s8) {
                if model.canOfferImport {
                    HeaderPill("Bring in iPhone contacts", isProminent: true) {
                        Task { await chooseFromPhone() }
                    }
                } else {
                    HeaderPill("Add contact") { editing = ContactEditing(card: nil) }
                }
            }
            if !model.calls.isEmpty { RecentCallsCard(model: model, onSeeAll: model.onSeeAllCalls) }
            if let notice = model.notice {
                NoticeLine(text: notice) { model.notice = nil }
            }
            if let progress = model.progress {
                ImportProgress(progress: progress)
            }
            if !model.canOfferImport, model.deviceAccess == .denied, model.device != nil {
                Text("Totality can't see your iPhone contacts. You can still add contacts here, or allow access in Settings.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                OpenSettingsButton()
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: iPhone Contacts

    /// Asks for access the first time, then lists what can be copied. With limited access the system
    /// picker adds more first, without asking for everything (section 4).
    private func chooseFromPhone(afterPicker: Bool = false) async {
        #if DEBUG
        if model.peopleFixture { return }
        #endif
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

extension ContactsModel {
    var canOfferImport: Bool {
        #if DEBUG
        if peopleFixture { return true }
        #endif
        return device != nil && deviceAccess != .denied
    }

    var listGroups: (favorites: [ContactCard], everyone: [ContactCard]) {
        var groups = peopleGroups
        #if DEBUG
        // The illustration shows the second Dana in the merge suggestion only.
        if peopleFixture, label == nil, let pair = duplicatePairs.first {
            groups.everyone.removeAll { $0.id == pair.other.id || $0.id == pair.keep.id }
        }
        #endif
        return groups
    }

    func birthdayLine(_ next: Birthdays.Upcoming) -> String {
        let day = Birthdays.when(next, in: calendar).capitalized
        guard let age = next.turning else { return day }
        #if DEBUG
        if peopleFixture, next.card.username == "leo_marsh" { return "\(day), he’s \(age)" }
        #endif
        return "\(day), turning \(age)"
    }
}
