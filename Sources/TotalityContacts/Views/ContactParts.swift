import SwiftUI
import TotalityCore
import TotalityUI
#if os(iOS) && canImport(ContactsUI)
import ContactsUI
#endif

/// One person in the list: face, name and the quiet line, as on the canvas.
struct ContactRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let card: ContactCard
    let summary: (text: String, isLink: Bool)

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if card.photo == nil, card.username == nil, !card.company.isEmpty {
                TileIconSquare("person", color: theme.textTertiary.color, size: Metric.groupFace)
            } else {
                PersonFace(photo: card.photo, name: card.shownName, diameter: Metric.groupFace)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(card.shownName)
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                if !summary.text.isEmpty {
                    Text(summary.text)
                        .font(Typeface.caption.weight(summary.isLink ? .semibold : .regular))
                        .foregroundStyle(summary.isLink ? theme.accent.color : theme.textSecondary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
        }
        .frame(minHeight: Space.s7 + Space.s1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A tile's small capital label, such as FAVORITES or a list letter.
struct SectionLetter: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

struct DuplicateBanner: View {
    let name: String
    let merge: () -> Void

    var body: some View {
        let theme = Theme.current
        SideBySide(alignment: .center, spacing: Space.s2) {
            Image(systemName: "person.2")
                .foregroundStyle(theme.gold.color)
                .accessibilityHidden(true)
            Text("\(name) is here twice")
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HeaderPill("Merge", action: merge)
                .fixedSize()
        }
        .padding(.vertical, Space.s3)
        .padding(.horizontal, Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// Opens the next birthday’s card.
struct BirthdayBanner: View {
    let upcoming: Birthdays.Upcoming
    let detail: String

    var body: some View {
        let theme = Theme.current
        SideBySide(alignment: .center) {
            Text("🎂")
                .font(Typeface.title)
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(upcoming.card.shortName)’s birthday")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(Typeface.caption).accessibilityHidden(true)
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Favorites, then each label. The chosen one is the group that Mail all writes to.
struct LabelPills: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let labels: [String]
    let hasFavorites: Bool
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                HeaderPill(hasFavorites ? "Favorites" : "All", systemImage: hasFavorites ? "star" : nil,
                           isProminent: selection == nil) { withMotion(Motion.snappy) { selection = nil } }
                    .accessibilityAddTraits(selection == nil ? .isSelected : [])
                ForEach(labels, id: \.self) { label in
                    FilterPill(label, isSelected: selection == label) { withMotion(Motion.snappy) { selection = label } }
                }
            }
        }
        .scrollClipDisabled(!typeSize.isAccessibilitySize)
    }
}

/// "Encrypting 212 of 480", while an import seals cards.
struct ImportProgress: View {
    let progress: ContactsModel.Progress

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Encrypting \(progress.done) of \(progress.total)")
                .font(Typeface.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                .tint(theme.accent.color)
        }
        .itemCard()
    }
}

/// A one-off line about what just happened, with a button to put it away.
struct NoticeLine: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        let theme = Theme.current
        HStack(alignment: .top, spacing: Space.s2) {
            Text(text)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
            }
            .buttonStyle(TextPress())
            .accessibilityLabel("Dismiss")
        }
    }
}

/// The line under the list. It's literally true: cards are sealed on the device and the server holds only
/// ciphertext (rule 5).
struct PrivacyLine: View {
    var body: some View {
        Label("Your contacts and call history are end-to-end encrypted and sync across your devices.", systemImage: "lock")
            .labelStyle(.snug)
            .font(Typeface.micro)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ContactsMessage: View {
    let systemImage: String
    let title: String
    let detail: String

    var body: some View {
        ScrollView {
            ProblemCard(title, systemImage: systemImage, detail: detail)
                .padding(Space.s4)
        }
    }
}

struct OpenSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        #if os(iOS)
        TileButton("Open settings", systemImage: "gear") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        #endif
    }
}

/// The system's contact access picker, which lets someone on limited access share more contacts without
/// sharing them all (iOS 18 and later).
enum DevicePicker {
    static var isAvailable: Bool {
        #if os(iOS) && canImport(ContactsUI)
        if #available(iOS 18.0, *) { return true }
        #endif
        return false
    }
}

extension View {
    @ViewBuilder
    func devicePicker(isPresented: Binding<Bool>, onDone: @escaping () -> Void) -> some View {
        #if os(iOS) && canImport(ContactsUI)
        if #available(iOS 18.0, *) {
            contactAccessPicker(isPresented: isPresented) { _ in onDone() }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension View {
    @ViewBuilder
    func contactPage<Item: Identifiable, Page: View>(item: Binding<Item?>,
                                                     @ViewBuilder content: @escaping (Item) -> Page) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }

    @ViewBuilder
    func contactPage<Page: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Page) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }
}
