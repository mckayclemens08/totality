import SwiftUI
import TotalityCore
import TotalityMessages
import TotalityPhotos
import TotalityUI

struct ModuleSharingEnvironment: ViewModifier {
    let chatPresenter: ChatSharePresenter?
    let photoSaver: (any PhotoCopySaver)?
    let groupPresenter: GroupFilePresenter?
    var groupDocs: GroupDocPresenter? = nil

    func body(content: Content) -> some View {
        content
            .environment(\.chatSharePresenter, chatPresenter)
            .environment(\.photoCopySaver, photoSaver)
            .environment(\.groupFilePresenter, groupPresenter)
            .environment(\.groupDocPresenter, groupDocs)
    }
}

@MainActor
final class SessionPhotoCopySaver: PhotoCopySaver {
    let photos: PhotosModel
    let isCurrent: @MainActor @Sendable () -> Bool

    init(photos: PhotosModel, isCurrent: @escaping @MainActor @Sendable () -> Bool) {
        self.photos = photos
        self.isCurrent = isCurrent
    }

    func savePhotoCopy(_ data: Data, from source: PhotoCopySource, access: PhotoCopyAccess) async throws {
        try await photos.savePhotoCopy(data, from: source, access: PhotoCopyAccess(
            recheck: {
                guard self.isCurrent() else { throw PhotoCopyError.unavailable }
                try await access.recheck()
            },
            isCurrent: { self.isCurrent() && access.isCurrent() }
        ))
    }
}

struct ModuleChatShareSheet: View {
    let messages: MessagesModel
    let request: ShareRequest
    let session: ContentSession
    let isCurrent: @MainActor () -> Bool
    let openDraft: (@MainActor (String) -> Bool)?
    @Environment(\.dismiss) private var dismiss
    @State private var draftFailed = false

    var body: some View {
        VStack(spacing: 0) {
            if draftFailed {
                Text("That chat is unavailable. Choose a different chat.")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.danger.color)
                    .padding(Space.s3)
            }
            ShareToChatSheet(
                model: messages, request: request, owner: session.owner, canDeliver: isCurrent,
                onDraft: draftAction,
                onDone: { dismiss() }
            )
        }
        .background(Backdrop())
    }

    private var draftAction: (@MainActor (String) -> Void)? {
        guard let openDraft else { return nil }
        return { chat in
            if isCurrent(), openDraft(chat) { dismiss() }
            else { draftFailed = true }
        }
    }
}
