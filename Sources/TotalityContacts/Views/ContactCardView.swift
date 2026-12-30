import SwiftUI
import TotalityCore
import TotalityUI

/// One card, as on the approved canvas (artboard ContactCard): the face, name and @username, the labels, four
/// actions, the fields, and the line saying where it came from. Call and Text hand the number to the
/// iPhone's own apps; Message and Mail open Totality's, and nothing is sent without the person's press.
struct ContactCardView: View {
    @Bindable var model: ContactsModel
    let id: UUID
    let onClose: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing = false
    @State private var sharing = false
    @State private var addingTask = false
    @State private var merging = false
    @State private var linking = false
    @State private var confirmDelete = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            Group {
                if let card = model.card(id) {
                    ScrollView { page(card).padding(Space.s4) }
                        .contactPage(isPresented: $editing) {
                            ContactEditor(model: model, original: card) { _ in editing = false }
                        }
                        .sheet(isPresented: $sharing) {
                            ShareCardSheet(model: model, card: card) { sharing = false }
                        }
                        .sheet(isPresented: $addingTask) {
                            AddToTasksSheet(draft: model.taskDraft(for: card), maker: model.taskMaker) { made in
                                addingTask = false
                                if let made { model.notice = made.line }
                            }
                        }
                        .sheet(isPresented: $merging) {
                            MergeSheet(model: model, keep: card) { merging = false }
                        }
                        .sheet(isPresented: $linking) {
                            LinkSheet(model: model, card: card) { linking = false }
                        }
                        .confirmationDialog("Delete \(card.shownName)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) {
                                Task {
                                    await model.delete(card)
                                    onClose()
                                }
                            }
                        } message: {
                            Text("It stays in Recently deleted for 30 days, on every device.")
                        }
                } else {
                    ContactsMessage(systemImage: "person.crop.circle.badge.questionmark", title: "This card is gone", detail: "It may have been deleted on another device.")
                }
            }
            .background(Backdrop())
            .sheetHeader("", close: "Back", onClose: onClose) {
                if let card = model.card(id), !card.isDeleted {
                    HeaderButton("Edit", systemImage: "square.and.pencil") { editing = true }
                    menu(card)
                }
            }
        }
        .tint(theme.accent.color)
    }

    private func menu(_ card: ContactCard) -> some View {
        HeaderMenu("More", systemImage: "ellipsis") {
            AskTotalityMenuButton(context: AIAskContext(
                id: card.id.uuidString, module: .contacts
            ))
            Button(card.isFavourite ? "Remove from Favorites" : "Add to Favorites", systemImage: card.isFavourite ? "star.slash" : "star") {
                Task { await model.toggleFavourite(card) }
            }
            if let address = card.totalityAddress {
                Button(address, systemImage: "envelope") { sendMail(to: address) }
                    .disabled(model.onMail == nil)
            }
            Button("Share card", systemImage: "square.and.arrow.up") { sharing = true }
            if model.taskMaker != nil {
                Button("Add to Tasks", systemImage: "checklist") { addingTask = true }
            }
            if card.username == nil {
                Button("Link to @username", systemImage: "link") { linking = true }
            } else {
                Button("Unlink profile", systemImage: "link.badge.plus") { Task { await model.unlink(card) } }
            }
            Menu("About this card", systemImage: "info.circle") {
                Text(footer(card))
            }
            Button("Merge with…", systemImage: "arrow.triangle.merge") { merging = true }
            Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
        }
    }

    @ViewBuilder
    private func page(_ card: ContactCard) -> some View {
        let theme = Theme.current
        VStack(spacing: Metric.tileGap) {
            VStack(spacing: Space.s1) {
                ContactFace(model: model, card: card, diameter: Metric.attachment)
                Text(card.name)
                    .font(Typeface.display)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.center)

                if !card.nickname.isEmpty, card.nickname != card.name {
                    Text("“\(card.nickname)”")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if let handle = card.handle {
                    Text(handle)
                        .font(Typeface.homeMusicArtist)
                        .foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(.center)
                }
                if !card.company.isEmpty {
                    Text(card.company)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if card.isDeleted {
                VStack(spacing: Space.s2) {
                    Text("In Recently deleted, \(model.daysLeft(card)) days left.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    TileButton("Restore", systemImage: "arrow.uturn.backward", isProminent: true) { Task { await model.restore(card) } }
                }
            } else {
                actions(card)
            }
            if let notice = model.notice {
                NoticeLine(text: notice) { model.notice = nil }
            }
            fields(card)
            if !card.notes.isEmpty {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Notes").font(Typeface.homeMusicArtist).foregroundStyle(theme.textSecondary.color)
                    Text(card.notes).font(Typeface.body).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).itemCard()
            }
            if !card.labels.isEmpty {
                RowsCard { FieldRow(row: .init(key: "Labels", value: card.labels.joined(separator: ", "))) }
            }
            let calls = model.history(for: card)
            if !calls.isEmpty {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Calls").font(Typeface.caption.weight(.medium)).foregroundStyle(theme.textSecondary.color)
                    RowsCard {
                        ForEach(calls) { call in
                            Button {
                                onClose()
                                model.onSeeAllCalls?()
                            } label: {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "phone").foregroundStyle(theme.pine.color)
                                    Text(call.historyDetail(now: model.now, calendar: model.calendar)).font(Typeface.callout)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(Typeface.caption)
                                }
                                .frame(minHeight: Space.s7 + Space.s3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .disabled(model.onSeeAllCalls == nil)
                        }
                    }
                }
            }
        }
    }

    // MARK: Actions

    /// Only the actions the card can do: Message and Profile when it's linked to an @username, Mail when it
    /// has an address, Call and Text when it has a number.
    @ViewBuilder
    private func actions(_ card: ContactCard) -> some View {
        let mails = Self.mailAddresses(card)
        let phones = callChoices(card)
        let preferredPhone = model.preferredPhone(for: card)
        let handle = card.username
        if handle != nil || !mails.isEmpty || preferredPhone != nil {
            // Order matching person-light.jpg: Message, Call, Mail, Profile (Text stays reachable in fields).
            let count = (handle == nil ? 0 : 2) + (mails.isEmpty ? 0 : 1) + (preferredPhone == nil ? 0 : 1)
            let columns = typeSize.isAccessibilitySize ? 1 : typeSize > .xLarge ? min(count, 3) : count
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s2), count: columns), spacing: Space.s2) {
                if let handle {
                    ActionTile("Message", systemImage: "message", isEnabled: model.onMessage != nil) { openMessage(handle) }
                }
                if let phone = preferredPhone {
                    ActionTile("Call", systemImage: "phone") { open("tel", phone) }
                        .contextMenu {
                            if phones.count > 1 {
                                ForEach(phones, id: \.self) { number in
                                    Button(number == phone ? "\(number) (default)" : number, systemImage: "phone") {
                                        Task { await model.rememberPhone(number, for: card) }
                                        open("tel", number)
                                    }
                                }
                            } else {
                                Button("Call \(phone)", systemImage: "phone") { open("tel", phone) }
                            }
                            Button("Text \(phone)", systemImage: "text.bubble") { open("sms", phone) }
                        }
                }
                if mails.count > 1 {
                    Menu {
                        ForEach(mails, id: \.self) { address in Button(address) { sendMail(to: address) } }
                    } label: { ActionLabel(title: "Mail", systemImage: "envelope", isEnabled: model.onMail != nil) }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Mail")
                    .disabled(model.onMail == nil)
                } else if !mails.isEmpty {
                    ActionTile("Mail", systemImage: "envelope", isEnabled: model.onMail != nil) { sendMail(to: mails[0]) }
                }
                if let handle {
                    ActionTile("Profile", systemImage: "person", isEnabled: model.onProfile != nil) { openProfile(handle) }
                }
            }
        }
    }

    func callChoices(_ card: ContactCard) -> [String] {
        var seen = Set<String>()
        return card.phoneNumbers.filter { seen.insert($0).inserted }
    }

    func sendMail(to address: String) {
        guard let mail = model.onMail else { return }
        onClose()
        mail([address])
    }

    func openMessage(_ handle: String) {
        guard let message = model.onMessage else { return }
        onClose()
        message(handle)
    }

    func openProfile(_ handle: String) {
        guard let profile = model.onProfile else { return }
        onClose()
        profile(handle)
    }

    /// Totality Mail first when linked, then the card's own addresses.
    static func mailAddresses(_ card: ContactCard) -> [String] {
        var mails = card.emailAddresses
        if let address = card.totalityAddress, !mails.contains(where: { $0.lowercased() == address }) { mails.insert(address, at: 0) }
        return mails
    }

    /// Hands a number to the iPhone's Phone or Messages app. Only digits and a leading + go in the link.
    private func open(_ scheme: String, _ number: String) {
        guard let url = Self.phoneURL(scheme, number) else { return }
        openURL(url)
    }

    static func phoneURL(_ scheme: String, _ number: String) -> URL? {
        guard scheme == "tel" || scheme == "sms" else { return nil }
        let plus = number.trimmingCharacters(in: .whitespaces).hasPrefix("+") ? "+" : ""
        let digits = ContactSearch.digits(number)
        guard !digits.isEmpty else { return nil }
        return URL(string: "\(scheme):\(plus)\(digits)")
    }

    // MARK: Fields

    @ViewBuilder
    private func fields(_ card: ContactCard) -> some View {
        let rows = fieldRows(card)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    let row = rows[index]
                    if index > 0 { Divider() }
                    if row.isEmail {
                        Button { sendMail(to: row.value) } label: {
                            HStack {
                                FieldRow(row: row)
                                Image(systemName: "chevron.right").font(Typeface.caption)
                            }
                        }
                        .buttonStyle(SoftPress())
                        .disabled(model.onMail == nil)
                    } else {
                        FieldRow(row: row)
                    }
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
    }

    func fieldRows(_ card: ContactCard) -> [FieldRow.Row] {
        var rows: [FieldRow.Row] = []
        for phone in card.phones { rows.append(.init(key: phone.label, value: phone.value)) }
        for email in card.emails { rows.append(.init(key: email.label, value: email.value, isEmail: true)) }
        for place in card.addresses { rows.append(.init(key: place.label, value: place.oneLine)) }
        if let birthday = card.birthday { rows.append(.init(key: "Birthday", value: Birthdays.shown(birthday, in: model.calendar))) }
        return rows
    }

    private func footer(_ card: ContactCard) -> String {
        var parts: [String] = []
        if let origin = card.origin {
            parts.append("Copied from iPhone Contacts on \(Birthdays.dayMonth(origin.copiedAt, in: model.calendar)).")
            if model.twoWaySync { parts.append("Two-way sync is on.") }
        }
        parts.append("End-to-end encrypted. Call and Text open the iPhone's own apps.")
        return parts.joined(separator: " ")
    }
}

/// One of the four big actions on a card.
struct ActionTile: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let action: () -> Void

    init(_ title: String, systemImage: String, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        Button(action: action) { ActionLabel(title: title, systemImage: systemImage, isEnabled: isEnabled) }
            .buttonStyle(SoftPress())
            .disabled(!isEnabled)
    }
}

struct ActionLabel: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool

    private var symbolColor: Color {
        let theme = Theme.current
        guard isEnabled else { return theme.textTertiary.color }
        switch systemImage {
        case "message": return theme.blue.color
        case "phone": return theme.pine.color
        case "envelope": return theme.clay.color
        default: return theme.plum.color
        }
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            Image(systemName: systemImage)
                .font(Typeface.headline)
                .foregroundStyle(symbolColor)
                // One height for every symbol, so the words beside each other line up.
                .frame(minHeight: Space.s5)
            Text(title)
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(isEnabled ? theme.textPrimary.color : theme.textSecondary.color)
        }
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, minHeight: Metric.tabBar)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

struct FieldRow: View {
    struct Row: Identifiable {
        let key: String
        let value: String
        var isEmail = false
        var id: String { "\(key)|\(value)" }
    }

    let row: Row

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(row.value)
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.textPrimary.color)
                .textSelection(.enabled)
            Text(row.key)
                .font(Typeface.homeMusicArtist)
                .foregroundStyle(theme.textSecondary.color)
        }
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, minHeight: Space.s7 + Space.s3, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Profile photos are transient. They never replace the private photo in a saved or shared card.
struct ContactFace: View {
    let model: ContactsModel
    let card: ContactCard
    let diameter: CGFloat
    @State private var profile: PublicProfile?

    var body: some View {
        PersonFace(photo: card.photo ?? (profile?.username == card.username ? profile?.photo : nil),
                   name: card.shownName, diameter: diameter)
            .task(id: card.photo == nil ? card.username : nil) {
                profile = nil
                let result = await linkedProfile()
                if !Task.isCancelled { profile = result }
            }
    }

    func linkedProfile() async -> PublicProfile? {
        guard card.photo == nil, let handle = card.username, let directory = model.profiles else { return nil }
        #if DEBUG
        guard !model.peopleFixture else { return nil }
        #endif
        guard let result = try? await directory.profile(of: handle), result.username == handle else { return nil }
        return result
    }
}
