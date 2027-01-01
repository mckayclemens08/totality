import SwiftUI
import TotalityCore
import TotalityUI

/// One photo, full screen on black. Swipe or use the arrows to move between photos, pinch or double-tap to zoom,
/// swipe up for its info and down to close. The thumbnail shows at once, and the original replaces it once it's opened.
struct PhotoViewer: View {
    let model: PhotosModel
    let scope: PhotosModel.Scope
    let start: UUID
    /// Closes the viewer and starts selecting with this photo picked.
    var onSelect: ((UUID) -> Void)? = nil
    let onClose: () -> Void
    /// Photos whose full picture didn't open.
    @State private var unopened: Set<UUID> = []
    /// The camera and place of the photo on screen, read from its sealed original on this device.
    @State private var infoLines: [UUID: String] = [:]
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
        return (shown.isEmpty ? model.items(in: scope).map(\.id) : shown).compactMap { byID[$0] }
    }

    var body: some View {
        let items = items
        MediaViewer(items.map(viewed), current: currentID, onClose: onClose) { media in
            if let item = items.first(where: { $0.id.uuidString == media.id }) { page(item) }
        } controls: { media in
            if let item = items.first(where: { $0.id.uuidString == media.id }) { foot(item) }
        }
        .onBlack { media in
            if let item = items.first(where: { $0.id.uuidString == media.id }) { moreItems(item) }
        }
        #if os(iOS)
        .statusBarHidden()
        #endif
        .task(id: current) {
            guard let item = items.first(where: { $0.id == current }), item.details.isVideo,
                  let value = await model.info(item),
                  !Task.isCancelled else { return }
            infoLines[item.id] = value.line
        }
        .alert("Photos", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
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
            ZoomablePhoto(model: model, item: item, onClose: onClose,
                          onSwipeUp: scope == .recentlyDeleted ? nil : { showingInfo = true },
                          onInfo: { infoLines[item.id] = $0.line },
                          onFailed: { failed in
                              if failed { unopened.insert(item.id) } else { unopened.remove(item.id) }
                          })
        }
    }

    private var deleteTitle: String {
        scope == .recentlyDeleted ? "Delete this photo permanently?" : "Delete this photo?"
    }

    /// The album it's in names it, with the date beneath. With no album, the date is the name.
    private func viewed(_ item: PhotoItem) -> ViewedMedia {
        let title = model.viewerTitle(item)
        return ViewedMedia(id: item.id.uuidString, title: title.name, detail: title.detail, isSealed: true)
    }

    private var currentID: Binding<String?> {
        Binding(get: { (current ?? start).uuidString }, set: { current = $0.flatMap(UUID.init(uuidString:)) })
    }

    /// The caption, where and with what it was taken, then the actions.
    private func foot(_ item: PhotoItem) -> some View {
        let line = infoLines[item.id]
        return VStack(alignment: .leading, spacing: Space.s3) {
            if unopened.contains(item.id) {
                Text("The full photo couldn't be opened. What you see is its thumbnail.")
                    .font(Typeface.caption)
                    .foregroundStyle(PhotoOverlay.secondaryInk.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                if let caption = item.details.caption, !caption.isEmpty {
                    Text(caption).font(Typeface.body).lineLimit(3)
                }
                Text(line ?? " ")
                    .font(Typeface.callout)
                    .foregroundStyle(PhotoOverlay.secondaryInk.color)
                    .accessibilityHidden(line == nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if scope == .recentlyDeleted {
                    actionButton("Restore", systemImage: "arrow.uturn.backward") {
                        Task { await model.restore(item); closeIfGone() }
                    }
                    Spacer()
                    actionButton("Delete permanently", systemImage: "trash") { confirmingDelete = true }
                } else {
                    if model.sender != nil {
                        actionButton("Share", systemImage: "square.and.arrow.up") { sharingItem = item }
                        Spacer()
                    }
                    actionButton(item.details.favourite ? "Remove from Favorites" : "Favorite",
                                 systemImage: item.details.favourite ? "heart.fill" : "heart") {
                        Task { await model.toggleFavourite(item) }
                    }
                    Spacer()
                    albumMenu(item)
                    Spacer()
                    actionButton("Delete", systemImage: "trash") { confirmingDelete = true }
                }
            }
            .padding(.horizontal, Space.s4)
        }
    }

    @ViewBuilder private func moreItems(_ item: PhotoItem) -> some View {
        if scope != .recentlyDeleted {
            Section("End-to-end encrypted") {
                Button("Save to iPhone", systemImage: "square.and.arrow.down") { confirmingSave = true }
                    .disabled(isSaving)
                if model.taskMaker != nil {
                    Button("Add to Tasks", systemImage: "checklist") { addToTasks(item) }
                }
                Button("Info", systemImage: "info.circle") { showingInfo = true }
                Button("Edit caption", systemImage: "square.and.pencil") { showingInfo = true }
                if let onSelect {
                    Button("Select", systemImage: "checkmark.circle") { onSelect(item.id) }
                }
            }
        }
    }

    private func addToTasks(_ item: PhotoItem) {
        let when = item.date.formatted(date: .abbreviated, time: .shortened)
        taskDraft = TaskDraft(
            title: "",
            source: TaskSource(
                module: .photos, itemID: item.id.uuidString,
                title: item.details.isVideo ? "Video" : "Photo", detail: when
            )
        )
    }

    private func actionButton(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { actionIcon(systemImage) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func actionIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(Typeface.title)
            .foregroundStyle(PhotoOverlay.ink.color)
            .fixedIcon()
            .frame(width: Self.actionSize, height: Self.actionSize)
            .contentShape(Rectangle())
    }

    /// Apple's smallest comfortable tap target.
    private static let actionSize: CGFloat = Space.s6 + Space.s3

    private func albumMenu(_ item: PhotoItem) -> some View {
        Menu {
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
            actionIcon("rectangle.stack.badge.plus")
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
        // No cancel: iOS can't be stopped partway through adding to its Photos.
        var line = ProgressJob(module: .photos, name: item.details.isVideo ? "1 video" : "1 photo",
                               icon: "square.and.arrow.down", destination: "To your Photos", step: "Saving")
        line.opens = false
        let job = model.jobs.start(line)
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
                model.jobs.finish(job)
            } catch PhotoSaver.Failure.notAllowed {
                model.jobs.end(job)
                model.notice = "Totality isn't allowed to add to your Photos. You can allow it in Settings, under Privacy, then Photos."
            } catch {
                model.jobs.set(job, .failed(title: "Not saved", detail: "Try again from the photo"))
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
    var onSwipeUp: (() -> Void)? = nil
    var onInfo: (PhotoImport.Info) -> Void = { _ in }
    /// The viewer says so above its caption, clear of its buttons.
    var onFailed: (Bool) -> Void = { _ in }
    @State private var full: CGImage?
    @State private var thumbnail: CGImage?
    @State private var failed = false
    @State private var playingLive = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let theme = Theme.current
        GeometryReader { geometry in
            ZStack {
                Zoomable(onClose: onClose, onSwipeUp: onSwipeUp) {
                    ZStack {
                        PhotoPreview(item: item, thumbnail: thumbnail ?? model.cachedThumbnail(item), full: full)
                            .accessibilityLabel("Photo from \(item.date.formatted(date: .long, time: .shortened))")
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
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onChange(of: failed, initial: true) { onFailed(failed) }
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
                guard !Task.isCancelled else { return }
                if let thumbnail, item.details.blur == nil {
                    Task { await model.rememberBlur(item, image: thumbnail) }
                }
                let side = Int(max(geometry.size.width, geometry.size.height) * displayScale * 1.5)
                do {
                    let opened = try await model.viewerImage(item, side: max(side, 1_024))
                    guard !Task.isCancelled else { return }
                    full = opened.image
                    onInfo(opened.info)
                    if thumbnail == nil { await model.rememberBlur(item, image: opened.image) }
                } catch is CancellationError {
                } catch {
                    failed = true
                }
            }
        }
    }
}

extension PhotosModel {
    /// What the viewer's top says: the album it's in over the date and time, or else the date over the time.
    func viewerTitle(_ item: PhotoItem) -> (name: String, detail: String) {
        let day = item.date.formatted(.dateTime.month(.abbreviated).day())
        let time = item.date.formatted(date: .omitted, time: .shortened)
        let inAlbum = item.details.albumIDs.lazy.compactMap { self.album($0) }.first
        if let inAlbum { return (inAlbum.name, "\(day), \(time)") }
        return (item.date.formatted(date: .abbreviated, time: .omitted), time)
    }
}

/// The sealed dimensions determine the frame even before either image is available.
struct PhotoPreview: View {
    let item: PhotoItem
    let thumbnail: CGImage?
    var full: CGImage?

    var body: some View {
        Color.clear.aspectRatio(item.details.displayRatio, contentMode: .fit)
            .overlay {
                FadingPicture(full) { image in
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } placeholder: {
                    FadingPicture(thumbnail, blur: item.details.blur) { image in
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } placeholder: {
                        PageShape(.detail)
                    }
                }
            }
            .clipped()
    }
}
