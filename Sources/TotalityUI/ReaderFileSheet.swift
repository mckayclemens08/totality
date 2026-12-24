import SwiftUI
import TotalityCore

/// Choosing something from the Reader, the same way in Mail, Messages and a group's Docs.
public struct ReaderFileSheet: View {
    private let title: String
    private let action: String
    private let source: (any ReaderAttachmentSource)?
    private let tooLarge: String
    private let fits: @MainActor (ReaderAttachment) -> Bool
    private let onPick: @MainActor (ReaderAttachment) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ReaderAttachment]?
    @State private var query = ""
    @State private var selection: ReaderAttachment?
    @State private var loadError = false
    @State private var problem: String?
    @State private var retry = 0

    /// `onPick` does the work, and the sheet closes once it's done. What it throws is said here.
    public init(
        _ title: String, action: String, source: (any ReaderAttachmentSource)?, tooLarge: String = "",
        fits: @escaping @MainActor (ReaderAttachment) -> Bool = { _ in true },
        onPick: @escaping @MainActor (ReaderAttachment) async throws -> Void
    ) {
        self.title = title
        self.action = action
        self.source = source
        self.tooLarge = tooLarge
        self.fits = fits
        self.onPick = onPick
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SearchBox("Search docs and files", text: $query)
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.triangle") }
                    results
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(title, close: "Cancel", onClose: {
                selection = nil
                dismiss()
            })
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(selection != nil)
        .task(id: retry) { await load() }
        .task(id: selection) {
            guard let selection else { return }
            do {
                try await onPick(selection)
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch ReaderAttachmentError.missing {
                items?.removeAll { $0.id == selection.id }
                problem = "The original is gone."
            } catch ReaderAttachmentError.changed {
                problem = "The original changed. Choose it again."
                items = nil
                retry += 1
            } catch ReaderAttachmentError.tooLarge {
                problem = tooLarge + "."
            } catch {
                problem = "This item couldn’t be added. Try again."
            }
            self.selection = nil
        }
    }

    @ViewBuilder private var results: some View {
        if loadError {
            EmptyCard("The Reader couldn’t be opened", systemImage: "book") {
                HeaderPill("Try again", isProminent: true) { retry += 1 }
            }
        } else if let items {
            let matches = items.filter { query.isEmpty || $0.ref.preview.title.localizedCaseInsensitiveContains(query) }
            if let first = matches.first {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { item in
                        if item.id != first.id { Divider().padding(.horizontal, Space.s3) }
                        row(item)
                    }
                }
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
            } else {
                EmptyCard(query.isEmpty ? "Your library is empty" : "No matches", systemImage: query.isEmpty ? "book" : "magnifyingglass")
            }
        } else {
            LoadingCard("Reader", status: "Opening your library")
        }
    }

    private func row(_ item: ReaderAttachment) -> some View {
        let fits = fits(item)
        let size = ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file)
        return HStack(spacing: Space.s3) {
            Image(systemName: item.makesPDF ? "doc.text" : "book.closed")
                .font(Typeface.headline)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(item.ref.preview.title).font(Typeface.callout)
                Text(fits ? "\(item.detail) · \(size)" : "\(size) · \(tooLarge)")
                    .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
            Spacer(minLength: 0)
            if selection == item {
                ProgressView().accessibilityLabel("Adding")
            } else if fits {
                HeaderPill(action, isProminent: true) {
                    problem = nil
                    selection = item
                }
                .disabled(selection != nil)
                .accessibilityLabel("\(action) \(item.ref.preview.title)")
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s3)
    }

    private func load() async {
        loadError = false
        do {
            guard let source else { throw CancellationError() }
            let found = try await source.mailAttachments()
            guard !Task.isCancelled else { return }
            items = found
        } catch {
            if !Task.isCancelled { loadError = true }
        }
    }
}

public typealias GroupFilePresenter = @MainActor @Sendable (ReaderAttachment) -> AnyView

extension EnvironmentValues {
    /// Puts something from the Reader in a group's Docs. Nil where there are no groups to add to.
    @Entry public var groupFilePresenter: GroupFilePresenter? = nil
}
