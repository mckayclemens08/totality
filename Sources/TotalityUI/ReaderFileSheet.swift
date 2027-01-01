import SwiftUI
import TotalityCore

/// Choosing something from the Reader, the same way in Mail, Messages and a group's Docs. It's laid out as the
/// Library is, folders and linked Google Drive ones included, and a search covers all of it.
public struct ReaderFileSheet: View {
    private let title: String
    private let action: String
    private let source: (any ReaderAttachmentSource)?
    private let tooLarge: String
    private let fits: @MainActor (ReaderAttachment) -> Bool
    private let onPick: @MainActor (ReaderAttachment) async throws -> Void
    private let onPickFolder: (@MainActor (ReaderPlace) async -> String?)?
    private let foundSoFar: Int?
    /// Your own writing opens a question of how to add it, so its row leads on instead of adding.
    private let asksAboutWriting: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var picking = ReaderPicking()
    @State private var retry = 0

    /// `onPick` does the work, and the sheet closes once it's done. What it throws is said here. `onPickFolder` is for
    /// places that take a whole folder: it says what's wrong, or nothing once it has it.
    public init(
        _ title: String, action: String, source: (any ReaderAttachmentSource)?, tooLarge: String = "",
        fits: @escaping @MainActor (ReaderAttachment) -> Bool = { _ in true },
        onPickFolder: (@MainActor (ReaderPlace) async -> String?)? = nil, asksAboutWriting: Bool = false, foundSoFar: Int? = nil,
        onPick: @escaping @MainActor (ReaderAttachment) async throws -> Void
    ) {
        self.title = title
        self.action = action
        self.source = source
        self.tooLarge = tooLarge
        self.fits = fits
        self.onPick = onPick
        self.onPickFolder = onPickFolder
        self.foundSoFar = foundSoFar
        self.asksAboutWriting = asksAboutWriting
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    SearchBox("Find a book, doc or file", text: $query)
                    level(nil, query: query)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .safeAreaInset(edge: .bottom) { confirm }
            .sheetHeader(title, onClose: {
                picking.chosen = nil
                picking.folder = nil
                dismiss()
            })
            .navigationDestination(for: ReaderPlace.self) { place in
                ScrollView { level(place, query: "").padding(Space.s4) }
                    .background(Backdrop())
                    .safeAreaInset(edge: .bottom) { confirm }
                    .pushedHeader(place.title, isBackDisabled: picking.folder != nil) { folderButton(place) }
            }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(picking.isBusy)
        .task(id: picking.folder) {
            guard let folder = picking.folder, let onPickFolder else { return }
            let problem = await onPickFolder(folder)
            guard !Task.isCancelled else { return }
            picking.folder = nil
            if let problem { picking.problem = problem } else { dismiss() }
        }
        .task(id: picking.chosen) {
            guard let chosen = picking.chosen else { return }
            do {
                try await onPick(chosen)
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch ReaderAttachmentError.missing {
                picking.problem = "The original is gone."
                retry += 1
            } catch ReaderAttachmentError.changed {
                picking.problem = "The original changed. Choose it again."
                retry += 1
            } catch ReaderAttachmentError.tooLarge {
                picking.problem = tooLarge + "."
            } catch {
                picking.problem = "This item couldn’t be added. Try again."
            }
            picking.chosen = nil
        }
        .fullSheet()
    }

    /// A row is picked first, then this takes it.
    private var confirm: some View {
        HeaderPill(action, isProminent: true, expands: true) {
            picking.problem = nil
            picking.chosen = picking.selected
        }
        .disabled(picking.selected == nil || picking.isBusy)
        .padding(Space.s4)
    }

    @ViewBuilder private func folderButton(_ place: ReaderPlace) -> some View {
        if picking.folder == place {
            HStack(spacing: Space.s2) {
                // Only what's been found: how many there are isn't known until it's all read.
                if let foundSoFar {
                    Text("Found \(foundSoFar.formatted()) so far")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                ProgressView().accessibilityLabel("Reading the folder")
            }
        } else if onPickFolder != nil {
            HeaderPill("Add folder", isProminent: true) {
                picking.problem = nil
                picking.folder = place
            }
            .disabled(picking.isBusy)
        }
    }

    private func level(_ place: ReaderPlace?, query: String) -> some View {
        ReaderFileLevel(place: place, query: query, action: action, source: source, tooLarge: tooLarge, fits: fits, picking: picking, retry: retry, asksAboutWriting: asksAboutWriting)
    }
}

/// What's been chosen, shared by every folder that's open.
@MainActor @Observable private final class ReaderPicking {
    var chosen: ReaderAttachment?
    var selected: ReaderAttachment?
    var folder: ReaderPlace?
    var problem: String?
    var isBusy: Bool { chosen != nil || folder != nil }
}

/// One folder of the Library, or what a search found.
private struct ReaderFileLevel: View {
    let place: ReaderPlace?
    let query: String
    let action: String
    let source: (any ReaderAttachmentSource)?
    let tooLarge: String
    let fits: @MainActor (ReaderAttachment) -> Bool
    let picking: ReaderPicking
    let retry: Int
    let asksAboutWriting: Bool
    @State private var page: ReaderPage?
    @State private var found: ReaderPage?
    @State private var loadError = false
    @State private var tries = 0
    /// The words Google may be asked about, once the button for it is pressed.
    @State private var askedDrive: String?

    private struct Load: Equatable {
        let query: String
        let askingDrive: Bool
        let retry: Int
        let tries: Int
    }

    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let problem = picking.problem { StateBanner(problem, systemImage: "exclamationmark.triangle") }
            let shown = words.isEmpty ? page : found
            if loadError {
                EmptyCard(place == nil ? "The Reader couldn’t be opened" : "This folder couldn’t be opened", systemImage: place == nil ? "book" : "folder") {
                    HeaderPill("Try again", isProminent: true) { tries += 1 }
                }
            } else if let shown {
                if shown.folders.isEmpty, shown.files.isEmpty {
                    EmptyCard(!words.isEmpty ? "No matches" : place == nil ? "Your library is empty" : "Nothing in this folder",
                              systemImage: !words.isEmpty ? "magnifyingglass" : place == nil ? "book" : "folder")
                } else {
                    list(shown)
                }
                // Asking Google sends it the words, so it's a choice.
                if shown.canAskDrive {
                    HeaderPill("Search Google Drive", systemImage: "externaldrive") { askedDrive = words }
                }
            } else {
                LoadingCard(place?.title ?? "Reader", status: words.isEmpty ? "Opening" : "Searching")
            }
        }
        .task(id: Load(query: words, askingDrive: askedDrive == words, retry: retry, tries: tries)) { await load() }
    }

    private func list(_ page: ReaderPage) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(page.folders) { folder in
                if folder.id != page.folders.first?.id { Divider().padding(.horizontal, Space.s4) }
                NavigationLink(value: folder) { row(folder.title, folder.detail, icon: "folder", color: Theme.current.gold.color) { chevron } }
                    .buttonStyle(SoftPress())
                    .disabled(picking.isBusy)
            }
            ForEach(page.files) { file in
                if file.id != page.files.first?.id || !page.folders.isEmpty { Divider().padding(.horizontal, Space.s4) }
                if asksAboutWriting, file.makesPDF {
                    Button { picking.chosen = file } label: { row(file.ref.preview.title, "Your writing", icon: "doc.text", color: color(for: file)) { chevron } }
                        .buttonStyle(SoftPress())
                        .disabled(picking.isBusy)
                } else {
                    Button {
                        picking.problem = nil
                        picking.selected = file
                    } label: {
                        row(file.ref.preview.title, detail(of: file), icon: icon(for: file), color: color(for: file)) { mark(for: file) }
                    }
                    .buttonStyle(SoftPress())
                    .disabled(picking.isBusy || !fits(file))
                    .accessibilityLabel("\(action) \(file.ref.preview.title), \(detail(of: file))")
                    .accessibilityAddTraits(picking.selected == file ? .isSelected : [])
                }
            }
        }
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textTertiary.color)
            .accessibilityHidden(true)
    }

    private func row(_ title: String, _ detail: String?, icon: String, color: Color, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: Space.s3) {
            TileIconSquare(icon, color: color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.headline).lineLimit(2).multilineTextAlignment(.leading)
                if let detail { Text(detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color) }
            }
            Spacer(minLength: 0)
            trailing()
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func mark(for file: ReaderAttachment) -> some View {
        if picking.chosen == file {
            ProgressView().accessibilityLabel("Adding")
        } else if picking.selected == file {
            Image(systemName: "checkmark").font(Typeface.headline).accessibilityHidden(true)
        }
    }

    private func color(for file: ReaderAttachment) -> Color {
        let theme = Theme.current
        if file.mimeType.hasPrefix("image/") { return theme.teal.color }
        if file.mimeType == "application/pdf", !file.makesPDF { return theme.clay.color }
        return icon(for: file) == "book.closed" ? theme.pine.color : theme.blue.color
    }

    /// Google's own formats have no size until they're made into a PDF.
    private func detail(of file: ReaderAttachment) -> String {
        let size = file.byteCount > 0 ? ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file) : nil
        return [file.detail, size, fits(file) ? nil : tooLarge].compactMap { $0 }.joined(separator: " · ")
    }

    private func icon(for file: ReaderAttachment) -> String {
        if file.mimeType.hasPrefix("image/") { return "photo" }
        return !file.makesPDF && ["application/pdf", "application/epub+zip"].contains(file.mimeType) ? "book.closed" : "doc.text"
    }

    private func load() async {
        loadError = false
        do {
            guard let source else { throw ReaderAttachmentError.missing }
            if words.isEmpty {
                found = nil
                page = try await source.page(in: place)
            } else {
                found = nil
                try await Task.sleep(for: Motion.askingPause)
                let page = try await source.find(words, askingDrive: askedDrive == words)
                try Task.checkCancellation()
                found = page
            }
        } catch {
            if !Task.isCancelled { loadError = true }
        }
    }
}

public typealias GroupFilePresenter = @MainActor @Sendable (ReaderAttachment) -> AnyView
/// Picks a group and makes a doc there with these words, as a group doc of its own.
public typealias GroupDocPresenter = @MainActor @Sendable (_ writing: GroupDocText) -> AnyView

extension EnvironmentValues {
    /// Puts something from the Reader in a group's Docs. Nil where there are no groups to add to.
    @Entry public var groupFilePresenter: GroupFilePresenter? = nil
    @Entry public var groupDocPresenter: GroupDocPresenter? = nil
}
