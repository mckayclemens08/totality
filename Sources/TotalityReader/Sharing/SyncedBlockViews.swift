import SwiftUI
import TotalityCore
import TotalityUI

/// A synced block inside a group doc (step 6 mockup, Databases screens 17–21).
struct SyncedBlockCard: View {
    let source: String
    let docRoom: String
    let canEditDoc: Bool
    let lookup: SyncedBlockLookup?
    let onUnlink: (SyncedBlockInfo) async -> Bool
    @State private var info: SyncedBlockInfo?
    @State private var showingDetail = false

    var body: some View {
        let theme = Theme.current
        Group {
            if let info {
                switch info.state {
                case .deleted:
                    EmptyView()
                case .unavailable:
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Label("Block unavailable", systemImage: "lock").font(Typeface.callout)
                        Text("You may have lost access to the source document.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
                case .ready:
                    Button { showingDetail = true } label: {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Label(info.name, systemImage: "arrow.triangle.2.circlepath")
                                .font(Typeface.tileLabel)
                                .foregroundStyle(theme.textSecondary.color)
                            SharedBlockText(text: info.text)
                                .foregroundStyle(theme.textPrimary.color)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityHint("Synced block")
                }
            } else {
                HStack(spacing: Space.s2) {
                    ProgressView()
                    Text("Finding block").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .itemCard()
            }
        }
        .task(id: source) {
            // Edits made from another doc show up while this one is open.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .sheet(isPresented: $showingDetail, onDismiss: { Task { await load() } }) {
            if let info {
                SyncedBlockDetail(info: info, docRoom: docRoom, canEditDoc: canEditDoc, lookup: lookup, onUnlink: onUnlink)
            }
        }
    }

    private func load() async {
        guard let provider = lookup?() else {
            info = .unavailable(source)
            return
        }
        info = await provider.syncedBlock(source, near: docRoom)
    }
}

/// One block: edit it, see where else it's used, unlink it here or delete it everywhere.
struct SyncedBlockDetail: View {
    let info: SyncedBlockInfo
    let docRoom: String
    let canEditDoc: Bool
    let lookup: SyncedBlockLookup?
    let onUnlink: (SyncedBlockInfo) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isBusy = false
    @State private var problem: String?
    @State private var confirmingDelete = false
    @State private var uses: [SyncedBlockInfo.Use]?

    init(info: SyncedBlockInfo, docRoom: String, canEditDoc: Bool, lookup: SyncedBlockLookup?,
         onUnlink: @escaping (SyncedBlockInfo) async -> Bool) {
        self.info = info
        self.docRoom = docRoom
        self.canEditDoc = canEditDoc
        self.lookup = lookup
        self.onUnlink = onUnlink
        _text = State(initialValue: info.text)
    }

    private var others: [SyncedBlockInfo.Use] { (uses ?? []).filter { $0.room != docRoom } }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem {
                        ProblemCard("Couldn’t change the block", systemImage: "exclamationmark.triangle", detail: problem)
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        if info.canEdit {
                            TextField("", text: Binding(get: { text }, set: { text = String($0.prefix(SyncedBlockText.textLimit)) }), axis: .vertical)
                                .font(Typeface.body)
                                .lineLimit(3...12)
                                .raisedField()
                            Text("Edits appear in every linked document.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        } else if info.state == .deleted {
                            Text("This block was deleted everywhere.").font(Typeface.callout)
                        } else if info.state == .unavailable {
                            Text("You can’t open this block’s source document.").font(Typeface.callout)
                        } else {
                            SharedBlockText(text: info.text)
                        }
                    }
                    .itemCard()
                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text("Also in \(others.count) doc\(others.count == 1 ? "" : "s")").font(Typeface.headline)
                            ForEach(others, id: \.room) { use in
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(use.title).font(Typeface.callout)
                                    Text(use.audience).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .itemCard()
                            }
                        }
                    }
                    if canEditDoc {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            HeaderPill(info.state == .ready ? "Unlink here" : "Remove here", expands: true) { Task { await unlink() } }
                            Text(info.state == .ready ? "Keep a plain copy in this document. It will stop receiving edits."
                                 : "Take this block out of this document.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    if info.canEdit {
                        HeaderPill("Delete everywhere", systemImage: "trash", expands: true) { confirmingDelete = true }
                    }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .navigationTitle(info.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if info.canEdit {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isBusy ? "Saving…" : "Save") { Task { await save() } }
                            .disabled(isBusy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == info.text)
                    }
                }
            }
            .confirmationDialog(deleteTitle, isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete everywhere", role: .destructive) { Task { await deleteEverywhere() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes \(info.name) from every document that uses it. Unlinked copies stay as they are.")
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .interactiveDismissDisabled(isBusy)
        .task { uses = await lookup?()?.syncedBlockUses(info.room, near: docRoom) ?? [] }
    }

    private var deleteTitle: String {
        let count = others.count + 1
        return count == 1 ? "Delete this block?" : "Delete from \(count) documents?"
    }

    private func save() async {
        guard let provider = lookup?() else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await provider.editSyncedBlock(info.room, text: text, near: docRoom)
            dismiss()
        } catch {
            problem = (error as? SharedRoomError)?.message ?? "Check your connection and try again."
        }
    }

    private func unlink() async {
        isBusy = true
        defer { isBusy = false }
        if await onUnlink(info) { dismiss() } else { problem = "Couldn’t change this document. Try again." }
    }

    private func deleteEverywhere() async {
        guard let provider = lookup?() else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await provider.deleteSyncedBlock(info.room, near: docRoom)
            dismiss()
        } catch {
            problem = (error as? SharedRoomError)?.message ?? "Nothing was deleted. Try again."
        }
    }
}

/// Make a block, or put one already made into this doc (mockup screens 17–18, 21).
struct SyncedBlockPicker: View {
    let docRoom: String
    let lookup: SyncedBlockLookup?
    let onInsert: (String) async -> Bool
    /// Text selected in the doc: the picker opens on making a block from it, which then takes its place.
    var selectedText: String?
    @Environment(\.dismiss) private var dismiss
    @State private var blocks: [SyncedBlockInfo]?
    @State private var query = ""
    @State private var making = false
    @State private var name = ""
    @State private var text = ""
    @State private var isBusy = false
    @State private var problem: String?

    private var matches: [SyncedBlockInfo] {
        let words = query.lowercased().split(separator: " ")
        return (blocks ?? []).filter { block in
            words.allSatisfy { block.name.lowercased().contains($0) || block.text.lowercased().contains($0) }
        }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let problem {
                        ProblemCard("Couldn’t add the block", systemImage: "exclamationmark.triangle", detail: problem)
                    }
                    if making {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text("Block name").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
                            TextField("", text: Binding(get: { name }, set: { name = String($0.prefix(SyncedBlockText.nameLimit)) }))
                                .font(Typeface.body)
                                .raisedField()
                            TextField("", text: Binding(get: { text }, set: { text = String($0.prefix(SyncedBlockText.textLimit)) }), axis: .vertical)
                                .font(Typeface.body)
                                .lineLimit(3...10)
                                .raisedField()
                            Text("Edits appear in every linked document. Making a block doesn’t grant access to this document.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .itemCard()
                    } else if let blocks {
                        if blocks.isEmpty {
                            EmptyCard("No synced blocks", systemImage: "arrow.triangle.2.circlepath")
                        } else {
                            TextField("", text: $query, prompt: Text("Search blocks").foregroundStyle(theme.textTertiary.color))
                                .font(Typeface.body)
                                .raisedField()
                            ForEach(matches) { block in
                                Button { Task { await insert(block.room) } } label: {
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(block.name).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                                        if let first = block.usedIn.first {
                                            Text("\(first.title) · \(first.audience)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                        }
                                        Text(block.text).font(Typeface.callout).lineLimit(2).foregroundStyle(theme.textPrimary.color)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .itemCard()
                                }
                                .buttonStyle(SoftPress())
                            }
                        }
                        HeaderPill("Make synced block", systemImage: "plus", expands: true) { making = true }
                    } else {
                        HStack(spacing: Space.s2) {
                            ProgressView()
                            Text("Finding blocks").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .navigationTitle(making ? "Make synced block" : "Insert synced block")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if making {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isBusy ? "Making…" : "Make") { Task { await make() } }
                            .disabled(isBusy || name.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .task { blocks = await lookup?()?.syncedBlocks(near: docRoom) ?? [] }
            .onAppear {
                guard let selected = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines), !selected.isEmpty,
                      !making else { return }
                making = true
                text = String(selected.prefix(SyncedBlockText.textLimit))
                let firstLine = selected.split(separator: "\n").first.map(String.init) ?? selected
                name = String(firstLine.trimmingCharacters(in: CharacterSet(charactersIn: "#*_> ")).prefix(40))
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .interactiveDismissDisabled(isBusy)
    }

    private func insert(_ room: String) async {
        isBusy = true
        defer { isBusy = false }
        if await onInsert(room) { dismiss() } else { problem = "Check your connection and try again." }
    }

    private func make() async {
        guard let provider = lookup?() else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let room = try await provider.makeSyncedBlock(name: name, text: text, near: docRoom)
            if await onInsert(room) { dismiss() } else { problem = "The block was made but isn’t in this document yet. Insert it from the list." }
        } catch {
            problem = (error as? SharedRoomError)?.message ?? "Check your connection and try again."
        }
    }
}
