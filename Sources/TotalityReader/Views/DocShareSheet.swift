import SwiftUI
import TotalityUI

/// Everything about other people for one doc: who can open it, and the ways to share it.
struct DocShareSheet: View {
    let published: Bool
    var onPerson: (() -> Void)?
    var onChat: (() -> Void)?
    var onGroup: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    /// Only the person's own doc, and never a journal page.
    static func offered(_ item: ReaderItem, isBorrowed: Bool, isMine: Bool) -> Bool {
        item.kind == .note && item.journal == nil && !isBorrowed && isMine
    }

    /// A shared doc opens on its own screen, so a doc here is private unless its article is out.
    static func whoCanOpen(published: Bool) -> String {
        published ? "Anyone, as an article" : "Only you"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s3) {
                    GlassGroup {
                        LabeledContent("Who can open it", value: Self.whoCanOpen(published: published))
                            .padding(.vertical, Space.s3)
                    }
                    if onPerson != nil || onChat != nil || onGroup != nil {
                        GlassGroup {
                            VStack(spacing: 0) {
                                if let onPerson { row("Share with a person", "person.badge.plus", onPerson) }
                                if let onChat {
                                    if onPerson != nil { RowLine() }
                                    row(ShareWords.chat, "bubble.left", onChat)
                                }
                                if let onGroup {
                                    if onPerson != nil || onChat != nil { RowLine() }
                                    row("Add to a group", "person.3", onGroup)
                                }
                            }
                        }
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Share", onClose: { dismiss() })
        }
        .halfSheet()
    }

    private func row(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name)
                Spacer()
                Image(systemName: symbol).accessibilityHidden(true)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "Linked from, 2 docs", at the end of the page.
struct LinkedFromCard: View {
    let value: String
    let action: () -> Void

    /// Nil when there's nothing to show. Same-titled docs live in the same list.
    static func label(links: Int, sameTitled: Int) -> String? {
        let count = links > 0 ? links : sameTitled
        guard count > 0 else { return nil }
        let docs = count == 1 ? "1 doc" : "\(count) docs"
        return links > 0 ? docs : "\(docs) with this title"
    }

    var body: some View {
        Button(action: action) {
            GlassGroup {
                HStack {
                    Text("Linked from").font(Typeface.headline)
                    Spacer()
                    Text(value)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(minHeight: Metric.headerButton)
                .padding(.vertical, Space.s2)
            }
        }
        .buttonStyle(.plain)
    }
}
