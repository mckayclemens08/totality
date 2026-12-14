import Foundation
import SwiftUI
import TotalityCore
import TotalityUI

struct ViewablePostPhoto: View {
    let model: SocialModel
    let post: SocialPost
    let item: PostMedia
    var likesOnDoubleTap = false
    var fit = false
    @State private var opensViewer = false
    @Environment(\.photoCopySaver) private var saver
    @Environment(\.scenePhase) private var scenePhase
    @State private var checked: CopyCheck?

    private struct CopyCheck: Equatable {
        let post: UUID
        let media: String
        let revision: UUID
        let active: Bool
    }

    var body: some View {
        let check = CopyCheck(post: post.id, media: item.path, revision: model.sharedAudienceRevision,
                              active: scenePhase == .active && saver != nil)
        return PostPhoto(model: model, item: item, fit: fit, onOpen: { opensViewer = true }, onLike: likeAction)
            .contextMenu {
                let state = model.photoCopyStates[post.id]?[item.path]
                if let saver, checked == check, check.active, model.photoCopySourceIsCurrent(post),
                   state != .unavailable, post.allowsPhotoCopy(item, publicAccount: true) {
                    Button(state == .saved ? "Saved to Totality Photos" : "Save to Totality Photos", systemImage: "arrow.down.to.line") {
                        Task { await model.savePhotoCopy(item, from: post, using: saver, report: true) }
                    }
                    .disabled(state == .saving || state == .saved)
                }
            }
            .task(id: check) {
                checked = nil
                guard check.active, await model.photoCopyAvailable(item, from: post), !Task.isCancelled else { return }
                checked = check
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $opensViewer) { viewer }
            #else
            .sheet(isPresented: $opensViewer) { viewer }
            #endif
    }

    private var likeAction: (() -> Void)? {
        guard likesOnDoubleTap else { return nil }
        return { Task { await model.like(post) } }
    }

    private var viewer: some View {
        PostPhotoViewer(model: model, post: post, item: item) { opensViewer = false }
    }
}

private struct PostPhotoViewer: View {
    let model: SocialModel
    let post: SocialPost
    let item: PostMedia
    let close: () -> Void
    @Environment(\.photoCopySaver) private var saver
    @Environment(\.scenePhase) private var scenePhase
    @State private var result: Result<ViewedPostPhoto, PhotoCopyError>?
    @State private var loaded: LoadKey?
    @State private var retry = 0

    private struct LoadKey: Equatable {
        let revision: UUID
        let active: Bool
        let retry: Int
    }

    var body: some View {
        let key = LoadKey(revision: model.sharedAudienceRevision, active: scenePhase == .active, retry: retry)
        return NavigationStack {
            VStack(spacing: Space.s2) {
                image(key == loaded && key.active ? result : nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if key == loaded, key.active, case .success(let viewed)? = result, viewed.allowsCopy,
                   let saver, model.photoCopySourceIsCurrent(post) {
                    PhotoCopyControls(state: model.photoCopyStates[post.id]?[item.path]) {
                        Task { await model.savePhotoCopy(item, from: post, using: saver) }
                    }
                }
            }
            .padding(Space.s3)
            .background(Backdrop())
            .navigationTitle(post.displayName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
            }
        }
        .tint(Theme.current.accent.color)
        .task(id: key) { await load(key) }
    }

    @ViewBuilder private func image(_ state: Result<ViewedPostPhoto, PhotoCopyError>?) -> some View {
        switch state {
        case .success(let viewed)?:
            if let decoded = PhotoDecode.image(viewed.data, side: MediaLimits.photoSide) {
                Image(decoded, scale: 1, label: Text("Photo")).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card))
            }
        case .failure(.unavailable)?:
            Text("This photo is no longer available.").font(Typeface.callout)
                .foregroundStyle(Theme.current.textSecondary.color)
        case .failure(.unreadable)?:
            VStack(spacing: Space.s3) {
                Text("This photo couldn’t be opened.").font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
                TileButton("Try again", systemImage: "arrow.clockwise") { retry += 1 }
            }
        case nil:
            ProgressView("Opening photo…")
        }
    }

    private func load(_ key: LoadKey) async {
        result = nil
        loaded = nil
        guard key.active else { return }
        let opened: Result<ViewedPostPhoto, PhotoCopyError>
        do {
            let viewed = try await model.photoForViewer(item, from: post)
            opened = PhotoDecode.image(viewed.data, side: MediaLimits.photoSide) == nil ? .failure(.unreadable) : .success(viewed)
        } catch PhotoCopyError.unavailable {
            opened = .failure(.unavailable)
        } catch {
            opened = .failure(.unreadable)
        }
        guard !Task.isCancelled, key.revision == model.sharedAudienceRevision else { return }
        result = opened
        loaded = key
    }
}
