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
                ForEach(message.attachments) { attachment in
                    MailAttachmentView(attachment: attachment, model: model)
                }
                if let route = message.route, let line = MailWording.route(for: message), message.marks.folder != .drafts {
                    Label(line, systemImage: route == .betweenAccounts ? "lock" : "info.circle")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.top, Space.s1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $addingContact) { seed in contactEditor?(seed) }
    }

    private var senderCard: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                header
                if isOpen && !message.isUnreadable {
                    AskTotalityButton(context: askContext)
                }
            }
            if isOpen && showingDetails { details }
        }
        .padding(Metric.tileGap)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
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
            PersonFace(photo: nil, name: message.from.displayName, diameter: isOpen ? Metric.headerButton : Space.s6)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(message.from.displayName)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(isOpen ? nil : 1)
                if isOpen {
                    let people = ListFormatter.localizedString(byJoining: message.to.map(\.displayName))
                    let recipients = people.isEmpty ? "No recipients listed" : "To \(people)"
                    Button {
                        withMotion(Motion.snappy) { showingDetails.toggle() }
                    } label: {
                        Text("\(recipients) · \(date)")
                            .font(Typeface.tileDetail)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(.plain)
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
            EmptyView()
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

    @State private var loadedImages = false
    @State private var rules: MailPageRules?
    @State private var didPrepare = false
    @State private var height = Space.s8

    private var allowsImages: Bool {
        loadedImages || model.mailbox.loadsImages(for: message)
    }

    var body: some View {
        switch message.body {
        case .plain(let text):
            plain(text)
        case .html(let html, let text):
            page(html, fallback: text)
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
            if MailHTML.hasRemoteImages(html), !allowsImages { imagesQuestion }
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
        }
        .task(id: allowsImages) {
            let images = allowsImages
            rules = await model.rules.list(allowingImages: images).map { MailPageRules(list: $0, allowsImages: images) }
            didPrepare = true
        }
    }

    private var imagesQuestion: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text(MailWording.imagesOff)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s4) {
                Button("Load images") { loadedImages = true }
                if model.mailbox.allowsAlwaysLoad(for: message) {
                    Button("Always load") {
                        Task { await model.alwaysLoadImages(from: message.from) }
                    }
                }
            }
            .font(Typeface.callout)
            .foregroundStyle(theme.accent.color)
            .buttonStyle(.plain)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.sm))
    }
}

/// Plain mail, with its web links made tappable.
enum MailText {
    static func linked(_ text: String) -> AttributedString {
        var linked = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return linked }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, url.scheme == "https" || url.scheme == "http",
                  let found = Range(match.range, in: text),
                  let range = Range(found, in: linked)
            else { continue }
            linked[range].link = url
        }
        return linked
    }
}
