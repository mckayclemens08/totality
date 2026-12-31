import SwiftUI
import TotalityCore
import TotalityUI

/// One photo, full screen. Swipe or use the arrows to move between photos, pinch or double-tap to zoom,
/// and swipe down to close. The thumbnail shows at once, and the original replaces it once it's opened.
struct PhotoViewer: View {
    let model: PhotosModel
    let scope: PhotosModel.Scope
    let start: UUID
    let onClose: () -> Void
    @State private var current: UUID?
    /// The photos when the viewer opened, so one moved out of this scope doesn't jump the pages.
    @State private var shown: [UUID] = []
    @State private var showingInfo = false
    /// A photo being added to Tasks (step 4). The title is typed; nothing reads the photo (decision 5).
    @State private var taskDraft: TaskDraft?
    @State private var confirmingSave = false
    @State private var confirmingDelete = false
    @State private var isSaving = false
    @State private var sharingItem: PhotoItem?

    private var items: [PhotoItem] {
        let byID = Dictionary(model.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return shown.compactMap { byID[$0] }
    }

    var body: some View {
        let items = items
        MediaViewer(items.map(viewed), current: currentID, onClose: onClose, onShare: shareAction(items)) { media in
            if let item = items.first(where: { $0.id.uuidString == media.id }) { page(item) }
        } controls: { media in
            if let item = items.first(where: { $0.id.uuidString == media.id }) { actions(item) }
        }
        .onAppear {
            shown = model.items(in: scope).map(\.id)
            current = start
        }
        .sheet(item: $sharingItem) { item in
            ShareSheet(model: model, items: [item], albumName: nil)
        }
        .addToTasksSheet($taskDraft, maker: model.taskMaker) { made in model.notice = made.line }
        .sheet(isPresented: $showingInfo) {
            if let item = items.first(where: { $0.id == current }) {
                PhotoInfoSheet(model: model, item: item)
            }
        }
        .confirmationDialog("Save to your Photos?", isPresented: $confirmingSave, titleVisibility: .visible) {
            Button("Save to Photos") { save() }
        } message: {
            Text("The copy in your device's Photos isn't sealed by Totality, and Photos may back it up to iCloud.")
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmingDelete && scope != .recentlyDeleted }, set: { confirmingDelete = $0 }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It goes to Recently deleted for \(PhotoLibrary.trashDays) days, on every device.")
        }
        .confirmsPermanentDelete(
            deleteTitle, detail: "It’s removed from every device and the server. This can’t be undone.",
            isPresented: Binding(get: { confirmingDelete && scope == .recentlyDeleted }, set: { confirmingDelete = $0 })
        ) { delete() }
    }

    @ViewBuilder private func page(_ item: PhotoItem) -> some View {
        if item.details.isVideo {
            SealedVideoView(model: model, item: item).padding(.vertical, Space.s8)
                .contentShape(Rectangle())
                // A video doesn't zoom, so a swipe up is free to open its info.
                .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { value in
                    guard scope != .recentlyDeleted, value.translation.height < -80,
                          abs(value.translation.height) > abs(value.translation.width) * 2 else { return }
                    showingInfo = true
                })
        } else {
            ZoomablePhoto(model: model, item: item, onClose: onClose)
        }
    }

    private var deleteTitle: String {
        scope == .recentlyDeleted ? "Delete this photo permanently?" : "Delete this photo?"
    }

    /// The caption is the title when there is one, with the date beneath it.
    private func viewed(_ item: PhotoItem) -> ViewedMedia {
        let day = item.date.formatted(date: .abbreviated, time: .omitted), time = item.date.formatted(date: .omitted, time: .shortened)
        let caption = item.details.caption.flatMap { $0.isEmpty ? nil : $0 }
        return ViewedMedia(id: item.id.uuidString, title: caption ?? day, detail: caption == nil ? time : "\(day) · \(time)", isSealed: true)
    }

    private var currentID: Binding<String?> {
        Binding(get: { current?.uuidString }, set: { current = $0.flatMap(UUID.init(uuidString:)) })
    }

    private func shareAction(_ items: [PhotoItem]) -> (() -> Void)? {
        guard scope != .recentlyDeleted, model.sender != nil, let item = items.first(where: { $0.id == current }) else { return nil }
        return { sharingItem = item }
    }

    private func actions(_ item: PhotoItem) -> some View {
        let theme = Theme.current
        // Packed together in one raised capsule, so six buttons fit a phone with room to spare.
        return HStack(spacing: Space.s1) {
            if scope == .recentlyDeleted {
                actionButton("Restore", systemImage: "arrow.uturn.backward") {
                    Task { await model.restore(item); closeIfGone() }
                }
                actionButton("Delete permanently", systemImage: "trash") { confirmingDelete = true }
            } else {
                actionButton(item.details.favourite ? "Unfavourite" : "Favourite",
                             systemImage: item.details.favourite ? "heart.fill" : "heart",
                             tint: item.details.favourite ? theme.accent.color : nil) {
                    Task { await model.toggleFavourite(item) }
                }
                actionButton("Info", systemImage: "info.circle") { showingInfo = true }
                if model.taskMaker != nil {
                    actionButton("Add to Tasks", systemImage: "checkmark.circle") {
                        let when = item.date.formatted(date: .abbreviated, time: .shortened)
                        taskDraft = TaskDraft(
                            title: "",
                            source: TaskSource(
                                module: .photos, itemID: item.id.uuidString,
                                title: item.details.isVideo ? "Video" : "Photo", detail: when
                            )
                        )
                    }
                }
                albumMenu(item)
                if isSaving {
                    ProgressView().frame(width: Self.actionSize, height: Self.actionSize).accessibilityLabel("Saving to Photos")
                } else {
                    actionButton("Save to Photos", systemImage: "square.and.arrow.down") { confirmingSave = true }
                }
                actionButton("Delete", systemImage: "trash") { confirmingDelete = true }
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s1)
        .neumorphic(.raised, in: Capsule())
    }

    private func actionButton(_ label: String, systemImage: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(Typeface.body.weight(.semibold))
                .foregroundStyle(tint ?? theme.textSecondary.color)
                .fixedIcon()
                .frame(width: Self.actionSize, height: Self.actionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Apple's smallest comfortable tap target.
    private static let actionSize: CGFloat = Space.s6 + Space.s3

    private func albumMenu(_ item: PhotoItem) -> some View {
        let theme = Theme.current
        return Menu {
            if model.albums.isEmpty {
                Text("Make an album in Albums first.")
            }
            ForEach(model.albums) { album in
                let isIn = item.details.albumIDs.contains(album.id)
                Button {
                    Task { await model.set(item, in: album, !isIn) }
                } label: {
                    if isIn { Label(album.name, systemImage: "checkmark") } else { Text(album.name) }
                }
            }
        } label: {
            Image(systemName: "rectangle.stack.badge.plus")
                .font(Typeface.body.weight(.semibold))
                .foregroundStyle(theme.textSecondary.color)
                .fixedIcon()
                .frame(width: Self.actionSize, height: Self.actionSize)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Add to album")
    }

    private func delete() {
        guard let item = items.first(where: { $0.id == current }) else { return }
        Task {
            if scope == .recentlyDeleted {
                await model.deleteForGood(item)
            } else {
                await model.moveToRecentlyDeleted(item)
            }
            closeIfGone()
        }
    }

    /// Restored or deleted photos leave this scope. With none left, the viewer closes.
    private func closeIfGone() {
        let ids = Set(model.items(in: scope).map(\.id))
        let next = current.flatMap { ids.contains($0) ? $0 : neighbour(of: $0) }
        shown.removeAll { !ids.contains($0) }
        if shown.isEmpty { onClose() } else { current = next.flatMap { shown.contains($0) ? $0 : nil } ?? shown.first }
    }

    private func neighbour(of id: UUID) -> UUID? {
        guard let index = shown.firstIndex(of: id) else { return nil }
        if shown.indices.contains(index + 1) { return shown[index + 1] }
        return index > 0 ? shown[index - 1] : nil
    }

    private func save() {
        guard let item = items.first(where: { $0.id == current }) else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if item.details.isVideo {
                    let file = try await model.exportMovie(item)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try await PhotoSaver.saveVideo(file)
                } else if item.details.isLive {
                    let file = try await model.exportMovie(item)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try await PhotoSaver.saveLive(still: try await model.original(item), motion: file)
                } else {
                    try await PhotoSaver.save(try await model.original(item))
                }
                model.notice = "Saved to your Photos."
            } catch PhotoSaver.Failure.notAllowed {
                model.notice = "Totality isn't allowed to add to your Photos. You can allow it in Settings, under Privacy, then Photos."
            } catch {
                model.notice = "The photo couldn't be saved. Try again in a moment."
            }
        }
    }
}

/// A photo that zooms. At normal size, a swipe down closes the viewer.
struct ZoomablePhoto: View {
    let model: PhotosModel
    let item: PhotoItem
    let onClose: () -> Void
    @State private var full: CGImage?
    @State private var thumbnail: CGImage?
    @State private var failed = false
    @State private var playingLive = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let theme = Theme.current
        GeometryReader { geometry in
            ZStack {
                Zoomable(onClose: onClose) {
                    ZStack {
                        if let image = full ?? thumbnail ?? model.cachedThumbnail(item) {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .scaledToFit()
                                .accessibilityLabel("Photo from \(item.date.formatted(date: .long, time: .shortened))")
                        } else {
                            LoadingCard("Photos", status: "Opening the photo")
                                .padding(.horizontal, Space.s4)
                        }
                        if playingLive { LiveMotionView(model: model, item: item) }
                    }
                }
                if item.details.isLive {
                    Label("Live", systemImage: "livephoto")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, Space.s2)
                        .padding(.vertical, Space.s1)
                        .neumorphic(.subtle, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.top, Space.s8 + Space.s5)
                        .padding(.leading, Space.s4)
                        .accessibilityLabel("Live Photo. Touch and hold to play.")
                }
                if failed {
                    Text("The full photo couldn't be opened. What you see is its thumbnail.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(Space.s3)
                        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.sm))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(Space.s5)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 12) {} onPressingChanged: { pressing in
                playingLive = pressing && item.details.isLive
            }
            .accessibilityAction(named: "Play Live Photo") {
                guard item.details.isLive else { return }
                playingLive = true
                Task {
                    try? await Task.sleep(for: .seconds(max(item.details.duration ?? 3, 1)))
                    playingLive = false
                }
            }
            .task(id: item.id) {
                thumbnail = await model.thumbnail(item)
                let side = Int(max(geometry.size.width, geometry.size.height) * displayScale * 1.5)
                do {
                    full = try await model.fullImage(item, side: max(side, 1_024))
                } catch is CancellationError {
                } catch {
                    failed = true
                }
            }
        }
    }
}
