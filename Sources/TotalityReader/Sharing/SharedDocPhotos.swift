import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import TotalityCore
import TotalityUI

/// Where a shared doc's photo is and the key that opens it. It travels only inside the doc's end-to-end
/// encrypted room. The photo itself is sealed on the device first, so the server holds bytes it can't open.
public struct SharedDocPhoto: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let isPNG: Bool
    public let byteCount: Int
    /// The sealed photo's pieces, in order. The server takes about 24 MB at once.
    public let locations: [String]
    /// A key made for this photo alone, never one from the person's own library.
    public let key: Data

    static let mostPieces = 8

    /// Whoever wrote it could have put anything in it.
    var isSound: Bool {
        key.count == 32 && (1...Self.mostPieces).contains(locations.count) && locations.allSatisfy { !$0.isEmpty && $0.utf8.count <= 500 }
            && byteCount > 0 && byteCount <= ReaderFile.wholeLimit
    }

    /// Seals a photo under a key of its own and sends it with `store`. Nothing readable leaves the device.
    static func sealed(
        _ photo: NotePhoto, isolation: isolated (any Actor)? = #isolation, store: (Data) async throws -> String
    ) async throws -> SharedDocPhoto {
        let key = try ObjectKey.generate()
        let sealed = try ContentCipher.seal(photo.data, key: key, objectID: photo.id)
        var locations: [String] = []
        var at = sealed.startIndex
        while at < sealed.endIndex {
            try Task.checkCancellation()
            let end = min(sealed.endIndex, at + GroupDocAttachmentCrypto.partSize)
            locations.append(try await store(Data(sealed[at..<end])))
            at = end
        }
        let made = SharedDocPhoto(id: photo.id, isPNG: photo.isPNG, byteCount: photo.data.count, locations: locations, key: key.rawBytes)
        guard made.isSound else { throw ReaderError.tooLargeToShow }
        return made
    }

    /// Opens a photo from its pieces.
    func opened(isolation: isolated (any Actor)? = #isolation, fetch: (String) async throws -> Data) async throws -> NotePhoto {
        var sealed = Data()
        for location in locations {
            sealed.append(try await fetch(location))
            guard sealed.count <= byteCount + 1024 else { throw CryptoError.malformedCiphertext }
        }
        let data = try ContentCipher.open(sealed, key: ObjectKey(bytes: key), objectID: id)
        return NotePhoto(id: id, data: data, isPNG: isPNG)
    }

    /// Posts carrying `photos`, each under the size limit. They go as a change with no paragraphs, which an
    /// older version of Totality reads as nothing new.
    static func posts(_ photos: [SharedDocPhoto], docID: UUID?) throws -> [SharedDocPost] {
        var posts: [SharedDocPost] = []
        var current: [SharedDocPhoto] = []
        func post(_ photos: [SharedDocPhoto]) -> SharedDocPost {
            var post = SharedDocPost(kind: .blocks, docID: docID, blocks: [])
            post.photos = photos
            return post
        }
        for photo in photos {
            if !current.isEmpty, try post(current + [photo]).encoded().utf8.count > SharedDocPost.byteLimit {
                posts.append(post(current))
                current = []
            }
            current.append(photo)
        }
        if !current.isEmpty { posts.append(post(current)) }
        return posts
    }
}

/// The photos a doc's Markdown names.
enum PhotoReferences {
    enum Piece: Equatable {
        case text(String)
        case photo(UUID)
    }

    private static let address = "totality-photo:([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})"

    static func ids(in text: String) -> Set<UUID> {
        guard text.contains("totality-photo:"), let find = try? NSRegularExpression(pattern: address) else { return [] }
        let all = text as NSString
        return Set(find.matches(in: text, range: NSRange(location: 0, length: all.length)).compactMap {
            UUID(uuidString: all.substring(with: $0.range(at: 1)))
        })
    }

    /// A paragraph as its words and its photos, in order.
    static func pieces(of text: String) -> [Piece] {
        guard text.contains("totality-photo:"),
              let find = try? NSRegularExpression(pattern: "!\\[[^\\]\\n]*\\]\\(\(address)[^)\\n]*\\)") else { return [.text(text)] }
        let all = text as NSString
        var out: [Piece] = []
        var at = 0
        func words(upTo end: Int) {
            let part = all.substring(with: NSRange(location: at, length: end - at)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { out.append(.text(part)) }
        }
        for match in find.matches(in: text, range: NSRange(location: 0, length: all.length)) {
            guard let id = UUID(uuidString: all.substring(with: match.range(at: 1))) else { continue }
            words(upTo: match.range.location)
            out.append(.photo(id))
            at = match.range.location + match.range.length
        }
        words(upTo: all.length)
        return out
    }
}

extension SharedDocsModel {
    /// Seals each photo under a key of its own and sends it up. Nothing readable leaves the device.
    func seal(_ photos: [NotePhoto], through rooms: any SharedRooms) async throws -> [SharedDocPhoto] {
        var out: [SharedDocPhoto] = []
        for photo in photos {
            try Task.checkCancellation()
            out.append(try await SharedDocPhoto.sealed(photo) { try await rooms.storeSealed($0) })
        }
        return out
    }

    /// One photo of a doc, for someone in it. Nil when this person can't open the doc, now or by the time it
    /// arrives, or when the room never said where the photo is.
    func photo(_ id: UUID, in room: String) async throws -> NotePhoto? {
        guard let me = own, mayOpenPhotos(in: room, as: me), let rooms = photoRooms else { return nil }
        if let kept = photoCache[room]?[id] { return kept }
        guard let record = doc(room)?.photos[id] else { return nil }
        let photo = try await record.opened { try await rooms.fetchSealed($0) }
        guard own == me, mayOpenPhotos(in: room, as: me) else { return nil }
        photoCache[room, default: [:]][id] = photo
        return photo
    }

    /// The photos `text` shows, and how many the room has that couldn't be fetched just now.
    func photos(in room: String, shownBy text: String) async -> (found: [NotePhoto], missing: Int) {
        var found: [NotePhoto] = []
        var missing = 0
        for id in PhotoReferences.ids(in: text).sorted(by: { $0.uuidString < $1.uuidString }) {
            if let photo = try? await photo(id, in: room) {
                found.append(photo)
            } else if doc(room)?.photos[id] != nil {
                missing += 1
            }
        }
        return (found, missing)
    }

    /// Those already opened, for a page that's just loading.
    func openedPhotos(in room: String) -> [NotePhoto] {
        guard let own, mayOpenPhotos(in: room, as: own) else { return [] }
        return Array((photoCache[room] ?? [:]).values)
    }

    private func mayOpenPhotos(in room: String, as me: String) -> Bool {
        isStillIn(room) && doc(room)?.member(me)?.isInvited == false
    }
}

/// A shared doc's paragraph for reading, with its photos where they stand.
struct SharedDocBlockView: View {
    let block: SharedBlock
    let room: String
    let shared: SharedDocsModel

    var body: some View {
        ForEach(Array(PhotoReferences.pieces(of: block.text).enumerated()), id: \.offset) { _, piece in
            switch piece {
            case .text(let text): SharedBlockText(text: text)
            case .photo(let id): SharedDocPhotoView(id: id, room: room, shared: shared)
            }
        }
    }
}

private struct SharedDocPhotoView: View {
    let id: UUID
    let room: String
    let shared: SharedDocsModel

    var body: some View {
        DocPhotoView(isKnown: shared.doc(room)?.photos[id] != nil) { try await shared.photo(id, in: room) }
    }
}

/// A doc's photo where it stands in the words: loading, shown, or not fetched with a way to try again.
struct DocPhotoView: View {
    let isKnown: Bool
    let load: () async throws -> NotePhoto?
    @State private var image: CGImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .accessibilityElement()
                    .accessibilityLabel("Photo")
                    .accessibilityAddTraits(.isImage)
            } else if failed {
                Button("Photo didn’t load. Try again") { attempt += 1 }
                    .buttonStyle(TextPress())
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.accent.color)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: "\(attempt) \(isKnown)") {
            failed = false
            guard let photo = try? await load() else {
                if !Task.isCancelled { failed = true }
                return
            }
            let made = await Task.detached { Self.decoded(photo.data) }.value
            guard !Task.isCancelled else { return }
            image = made
            failed = made == nil
        }
    }

    /// No bigger than a page needs, however big the photo is.
    private nonisolated static func decoded(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ] as CFDictionary)
    }
}
