import Foundation
import SwiftUI
import TotalityCore
import TotalityUI

struct ReaderAttachmentSheet: View {
    let composer: MailComposer
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ReaderAttachment]?
    @State private var query = ""
    @State private var selection: ReaderAttachment?
    @State private var loadError = false
    @State private var problem: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SearchBox("Search docs and files", text: $query)
                    if let problem { MailStrip(systemImage: "exclamationmark.triangle", text: problem, isWarning: true) }
                    results
                    status("Excludes Journal and temporary Drive previews.")
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Attach from Reader")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        selection = nil
                        dismiss()
                    }
                }
            }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(selection != nil)
        .task(id: retry) { await load() }
        .task(id: selection) {
            guard let selection else { return }
            do {
                try await composer.attachFromReader(selection, stillSelected: { self.selection == selection })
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
                problem = "Whole encoded message exceeds limit."
            } catch {
                problem = "This item couldn’t be attached. Try again."
            }
            self.selection = nil
        }
    }

    @ViewBuilder private var results: some View {
        if loadError {
            status("Reader couldn’t be opened.")
            TileButton("Try again", systemImage: "arrow.clockwise") { retry += 1 }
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
                status(query.isEmpty ? "No docs or files to attach." : "No matching docs or files.")
            }
        } else {
            ProgressView("Opening Reader…")
        }
    }

    private func row(_ item: ReaderAttachment) -> some View {
        let budget = composer.readerAttachmentBudget(item)
        let fits = item.fits(in: budget)
        let size = ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file)
        return HStack(spacing: Space.s3) {
            Image(systemName: item.makesPDF ? "doc.text" : "doc")
                .font(Typeface.headline)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(item.ref.preview.title).font(Typeface.callout)
                status(fits ? "\(item.detail) · \(size)" : "\(size) · Whole encoded message exceeds limit")
            }
            Spacer(minLength: 0)
            if selection == item {
                ProgressView().accessibilityLabel("Attaching")
            } else if fits {
                HeaderPill("Attach", isProminent: true) {
                    problem = nil
                    selection = item
                }
                .disabled(selection != nil)
                .accessibilityLabel("Attach \(item.ref.preview.title)")
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s3)
    }

    private func status(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
    }

    private func load() async {
        loadError = false
        do {
            guard let source = composer.model.readerAttachments else { throw CancellationError() }
            let found = try await source.mailAttachments()
            guard !Task.isCancelled else { return }
            items = found
        } catch {
            if !Task.isCancelled { loadError = true }
        }
    }
}
