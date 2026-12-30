import Foundation
import SwiftUI
import TotalityCore
import TotalityUI

/// One message in a conversation, folded to a line or open in full.
struct MailMessageView: View {
    let message: MailMessage
    let model: MailModel
    let isOpen: Bool
    let onToggle: () -> Void
    let onOpenLink: (URL) -> Void

    @State private var showingDetails = false
    @State private var addingContact: ContactSeed?
    @Environment(\.contactEditor) private var contactEditor

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Metric.tileGap) {
            senderCard
            if isOpen {
                notes
                MailBodyView(message: message, model: model, onOpenLink: onOpenLink)
                if !message.attachments.isEmpty {
                    GlassGroup {
                        ForEach(Array(message.attachments.enumerated()), id: \.element.id) { index, attachment in
                            if index > 0 { RowLine() }
                            MailAttachmentView(attachment: attachment, model: model)
                        }
                    }
                }
                if let route = message.route, let line = MailWording.route(for: message), message.marks.folder != .drafts {
                    Button { showingDetails.toggle() } label: {
                        Label(route == .outside ? outsideLine : line, systemImage: route == .betweenAccounts ? "lock" : "eye")
                    }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.top, Space.s1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $addingContact) { seed in contactEditor?(seed) }
    }

    private var outsideLine: String {
        #if DEBUG
        if model.hasDebugMailbox, message.subject == "Permit approved" { return "The ranger’s mail service can read this" }
        #endif
        if let account = message.outsideAccount { return "\(account.provider.name) can read this" }
        return "Outside mail services can read this"
    }

    private var senderCard: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                header
                if isOpen && showingDetails && !message.isUnreadable {
                    AskTotalityButton(context: askContext)
                }
            }
            if isOpen && showingDetails { details }
        }
    }

    private var askContext: AIAskContext {
        AIAskContext(
            id: MailMessageReference(id: message.id).itemID, module: .mail,
            allowsOneTimeRead: message.outsideAccount == nil
        )
    }

    private var header: some View {
        let theme = Theme.current
        let date = MailDate.short(message.date, now: model.today)
        return HStack(alignment: .center, spacing: Space.s3) {
            let badge = MailRow.badge(for: message.from.displayName, theme: theme)
            TileIconSquare(message.isUnreadable ? "lock" : badge.icon, color: badge.tone.color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(message.from.displayName)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(isOpen ? nil : 1)
                if isOpen {
                    let people = ListFormatter.localizedString(byJoining: message.to.map {
                        MailDraft.isMe($0, model.mailbox.address) || $0.key == message.outsideAccount?.address.lowercased() ? "you" : $0.displayName
                    })
                    let recipients = people.isEmpty ? "No recipients listed" : "to \(people)"
                    Button {
                        withMotion(Motion.snappy) { showingDetails.toggle() }
                    } label: {
                        Text("\(recipients) · \(date)")
                            .font(Typeface.homeMusicArtist)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(TextPress())
                    .accessibilityHint("Shows the full addresses")
                } else {
                    Text(message.preview)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if !isOpen {
                Text(date)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .tappable(onToggle)
    }

    /// The address itself, because a display name can say anything.
    private var details: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(message.outsideAccount?.provider.name ?? "Totality").font(Typeface.caption)
            if let route = MailWording.route(for: message) { Text(route).font(Typeface.caption) }
            detail("From", [message.from])
            detail("To", message.to)
            if !message.cc.isEmpty { detail("Cc", message.cc) }
            Text(message.date.formatted(date: .complete, time: .shortened))
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
            if contactEditor != nil, !message.isUnreadable, message.from.isWellFormed,
               model.people?.person(email: message.from.address) == nil {
                TileButton("Add to Contacts", systemImage: "person.badge.plus") {
                    let name = message.from.name.caseInsensitiveCompare(message.from.address) == .orderedSame ? "" : message.from.name
                    addingContact = ContactSeed(name: name, email: message.from.address)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func detail(_ label: String, _ people: [MailAddress]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(label)
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
            Text(people.isEmpty ? "No address listed" : people.map(\.address).joined(separator: ", "))
                .font(Typeface.tileDetail)
        }
        .foregroundStyle(Theme.current.textSecondary.color)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var notes: some View {
        if let warning = MailWording.warning(for: message) {
            MailStrip(systemImage: "exclamationmark.shield", text: warning, isWarning: true)
        }
        switch message.delivery {
        case .fine:
            if message.marks.folder == .sent {
                let status = model.lastDeliveryMessageID == message.id ? model.lastDelivery : []
                if status.isEmpty {
                    MailStrip(systemImage: "clock", text: "No reply yet")
                } else {
                    ForEach(status) { item in
                        MailStrip(systemImage: item.status == .delivered ? "checkmark" : item.status == .failed ? "exclamationmark.triangle" : "clock",
                                  text: item.address + " · " + item.detail, isWarning: item.status == .failed)
                    }
                }
            }
        case .notSent(let reason):
            MailStrip(systemImage: "exclamationmark.triangle", text: "Not sent. \(reason)", isWarning: true)
        case .bounced(let reason):
            MailStrip(systemImage: "exclamationmark.triangle", text: "Couldn't be delivered. \(reason)", isWarning: true)
        }
    }
}

/// A short notice displayed alongside mail content.
struct MailStrip: View {
    let systemImage: String
    let text: String
    var isWarning = false

    var body: some View {
        let theme = Theme.current
        Label(text, systemImage: systemImage)
            .font(Typeface.caption)
            .foregroundStyle(isWarning ? theme.danger.color : theme.textSecondary.color)
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.sm))
    }
}

/// A message's words. Plain mail is ordinary text. HTML goes in the sealed-off web view, and only once
/// its rules are ready, so a page can never appear before what contains it.
struct MailBodyView: View {
    let message: MailMessage
    let model: MailModel
    let onOpenLink: (URL) -> Void

    @State private var pictures = MailPictureConsent()
    @State private var rules: MailPageRules?
    @State private var didPrepare = false
    @State private var height = Space.s8

    private var allowsImages: Bool {
        pictures.allows(message, in: model.mailbox)
    }

    var body: some View {
        switch message.body {
        case .plain(let text):
            plain(text)
        case .html(let html, let text):
            #if DEBUG
            if model.hasDebugMailbox, message.subject == "Permit approved", !allowsImages {
                plain(text.replacingOccurrences(of: "Print this and carry it with you. ", with: ""))
                imagesQuestion(html)
            } else {
                page(html, fallback: text)
            }
            #else
            page(html, fallback: text)
            #endif
        case .unreadable:
            EmptyView()
        }
    }

    private func plain(_ text: String) -> some View {
        Text(text.isEmpty ? AttributedString("This message has no text.") : MailText.linked(text))
            .font(Typeface.body)
            .lineSpacing(Space.s1)
            .foregroundStyle(text.isEmpty ? Theme.current.textSecondary.color : Theme.current.textPrimary.color)
            .tint(Theme.current.accent.color)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                onOpenLink(url)
                return .handled
            })
    }

    private func page(_ html: String, fallback: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if let rules, rules.allowsImages == allowsImages {
                MailPage(document: MailHTML.document(html, allowingImages: rules.allowsImages), rules: rules, height: $height, onOpenLink: onOpenLink)
                    .frame(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.md)
                            .strokeBorder(Theme.current.textSecondary.color.opacity(0.25))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .id(rules.allowsImages)
            } else if didPrepare, rules == nil {
                if fallback.isEmpty {
                    Text("This message couldn’t be displayed.")
                        .font(Typeface.body)
                        .foregroundStyle(Theme.current.textSecondary.color)
                } else {
                    plain(fallback)
                }
            } else {
                ProgressView("Loading message…")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .frame(maxWidth: .infinity)
            }
            if MailHTML.hasRemoteImages(html), !allowsImages { imagesQuestion(html) }
        }
        .task(id: allowsImages) {
            let images = allowsImages
            rules = await model.rules.list(allowingImages: images).map { MailPageRules(list: $0, allowsImages: images) }
            didPrepare = true
        }
    }

    private func imagesQuestion(_ html: String) -> some View {
        let theme = Theme.current
        return GlassGroup {
            HStack(spacing: Space.s3) {
                Image(systemName: "photo.on.rectangle").foregroundStyle(theme.gold.color)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(MailHTML.pictureTitle(html)).font(Typeface.callout)
                    Text("Loading tells them you opened it").font(Typeface.homeMusicArtist)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                HeaderPill("Load") { pictures.loadOnce(message) }
            }.frame(minHeight: Space.s7 + Space.s1)
        }
        .contextMenu {
            if model.mailbox.allowsAlwaysLoad(for: message) {
                Button("Always load from \(message.from.address)") {
                    Task { await model.alwaysLoadImages(from: message.from) }
                }
            }
        }
    }
}

/// Plain mail, with its web links made tappable.
enum MailText {
    static func linked(_ text: String) -> AttributedString {
        AttributedString(text).linkingAddresses(webOnly: true)
    }
}
