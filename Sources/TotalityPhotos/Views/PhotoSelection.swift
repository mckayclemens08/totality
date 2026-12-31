import SwiftUI
import TotalityCore
import TotalityUI

/// The photos picked with Select, in the order picked. It holds ids, so it spans months and filters.
struct PhotoSelection: Equatable {
    static let limit = 100
    private(set) var ids: [UUID] = []

    var count: Int { ids.count }
    var title: String { "\(ids.count) selected" }
    func contains(_ id: UUID) -> Bool { ids.contains(id) }

    /// Picks or unpicks. False when it was full, so nothing changed.
    @discardableResult
    mutating func toggle(_ id: UUID) -> Bool {
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else {
            guard ids.count < Self.limit else { return false }
            ids.append(id)
        }
        return true
    }
}

extension PhotosModel {
    /// Puts each into `album`. One already there isn't written again.
    public func add(_ chosen: [PhotoItem], to album: PhotoAlbum) async {
        for item in chosen.prefix(PhotoSelection.limit) {
            guard let now = current(item), !now.details.albumIDs.contains(album.id) else { continue }
            await set(now, in: album, true)
        }
    }

    /// Each goes to Recently deleted, where it can be brought back.
    public func moveToRecentlyDeleted(_ chosen: [PhotoItem]) async {
        for item in chosen.prefix(PhotoSelection.limit) { await moveToRecentlyDeleted(item) }
    }
}

/// Share, Album and Delete for what's picked.
struct SelectionBar: View {
    let canShare: Bool
    let isEmpty: Bool
    let onShare: () -> Void
    let onAlbum: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: Space.s2) {
            if canShare { HeaderPill("Share", expands: true, action: onShare) }
            HeaderPill("Album", expands: true, action: onAlbum)
            HeaderPill("Delete", expands: true, isDestructive: true, action: onDelete)
        }
        .disabled(isEmpty)
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        // Solid, so the grid doesn't show through the buttons.
        .background(Backdrop().ignoresSafeArea())
    }
}

/// Add to album: the albums with how many each holds, and a new one.
struct AlbumPickerSheet: View {
    let model: PhotosModel
    let items: [PhotoItem]
    var onDone: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var newName = ""
    @State private var isAdding = false

    var body: some View {
        let theme = Theme.current
        PhotoSheetLayout("Add to album", canDismiss: !isAdding, onClose: { dismiss() }) {
            GlassGroup {
                LazyVStack(spacing: 0) {
                    ForEach(model.albums) { album in
                        Button { put(in: album) } label: {
                            HStack {
                                Text(album.name)
                                Spacer(minLength: Space.s4)
                                Text("\(model.summary(for: .album(album.id)).count)").foregroundStyle(theme.textSecondary.color)
                            }
                            .padding(.vertical, Space.s3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        RowLine()
                    }
                    Button {
                        newName = ""
                        naming = true
                    } label: {
                        Label("New album", systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, Space.s3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if isAdding { ProgressView().accessibilityLabel("Adding to the album") }
        }
        .disabled(isAdding)
        .interactiveDismissDisabled(isAdding)
        .halfSheet()
        .alert("New album", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newName
                Task {
                    if let album = await model.makeAlbum(named: name) { put(in: album) }
                }
            }
            .disabled(PhotoAlbum.tidy(newName) == nil)
        } message: {
            Text("Its name is sealed, so only your devices can read it.")
        }
        .fullSheet()
    }

    private func put(in album: PhotoAlbum) {
        isAdding = true
        Task {
            await model.add(items, to: album)
            isAdding = false
            onDone()
            dismiss()
        }
    }
}
