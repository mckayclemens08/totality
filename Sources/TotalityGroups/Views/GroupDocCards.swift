import SwiftUI
import TotalityCore
import TotalityUI

/// What a row in a group's Docs looks like: its icon, colour, name and the line under the name.
struct GroupDocLook: Equatable {
    var title: String
    var subtitle: String
    var systemImage: String
    var tone: Tone

    enum Tone: Equatable {
        case folder, pdf, photo, doc, database, list, wiki, locked

        var color: Color {
            let theme = Theme.current
            return switch self {
            case .folder, .database: theme.gold.color
            case .pdf: theme.clay.color
            case .photo: theme.pine.color
            case .doc: theme.blue.color
            case .list: theme.teal.color
            case .wiki: theme.plum.color
            case .locked: theme.textSecondary.color
            }
        }
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    static func folder(_ folder: GroupDocFolder) -> Self {
        Self(title: folder.name, subtitle: files(folder.count), systemImage: "folder", tone: .folder)
    }

    static func row(_ row: GroupDocRowItem) -> Self {
        let name = row.title as NSString
        let type = name.pathExtension.lowercased()
        let photos = ["jpg", "jpeg", "png", "heic", "gif", "webp"]
        var look: Self
        switch row.kind {
        case .list:
            let count = row.preview.itemCount.map { $0 == 1 ? " · 1 item" : " · \($0) items" } ?? ""
            look = Self(title: row.title, subtitle: "List" + count, systemImage: "checklist", tone: .list)
        case .database:
            look = Self(title: row.title, subtitle: "Database", systemImage: "tablecells", tone: .database)
        default:
            // A name with a full stop in it is only a file when it ends like one.
            if photos.contains(type) {
                look = Self(title: name.deletingPathExtension, subtitle: "Photo", systemImage: "photo.on.rectangle", tone: .photo)
            } else if type == "pdf" {
                look = Self(title: name.deletingPathExtension, subtitle: "PDF", systemImage: "doc.text", tone: .pdf)
            } else {
                look = Self(title: row.title, subtitle: "Doc", systemImage: "doc.text", tone: .doc)
            }
        }
        if let asked = row.asked {
            look.subtitle = "Getting this doc, asked \(GroupDocDay.text(asked))"
            look.tone = .locked
        } else if row.restricted {
            look.subtitle += " · Restricted"
        }
        return look
    }
}

/// One line of a card of docs, pages or choices: a coloured icon, a name, what it is, and a chevron.
struct GroupDocCardRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let systemImage: String
    let color: Color
    let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, systemImage: String, color: Color, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.color = color
        self.trailing = trailing()
    }

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            TileIconSquare(systemImage, color: color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                if let subtitle {
                    Text(subtitle).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
    }
}

extension GroupDocCardRow where Trailing == Chevron {
    init(_ title: String, subtitle: String? = nil, systemImage: String, color: Color) {
        self.init(title, subtitle: subtitle, systemImage: systemImage, color: color) { Chevron() }
    }
}

extension View {
    /// The one card a list of rows sits in. The rows stay lazy inside it.
    func docsCard() -> some View {
        padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

/// The top of a page inside Docs: back, the name over what it says about itself, and its buttons.
struct GroupDocsHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let backTitle: String
    let back: () -> Void
    let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, backTitle: String = "Back", back: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.backTitle = backTitle
        self.back = back
        self.trailing = trailing()
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let name = VStack(spacing: Space.s1) {
            Text(title).font(Typeface.headline).foregroundStyle(Theme.current.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
        }
        .multilineTextAlignment(.center)
        let buttons = HStack(spacing: Space.s2) { trailing }
        if typeSize.isAccessibilitySize {
            VStack(spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    HeaderButton(backTitle, systemImage: "chevron.left", action: back)
                    Spacer(minLength: 0)
                    buttons
                }
                name
            }
        } else {
            HStack(spacing: Space.s2) {
                HeaderButton(backTitle, systemImage: "chevron.left", action: back)
                name.frame(maxWidth: .infinity)
                buttons
            }
        }
    }
}
