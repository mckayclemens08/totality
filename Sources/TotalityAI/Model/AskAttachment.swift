import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import TotalityCore
import UniformTypeIdentifiers
import Vision

/// Something the person handed to one question. It's held in memory only until that question is asked:
/// never saved, never sent, and it gives Ask no way back into where it came from.
struct AskAttachment: Identifiable, Equatable, Sendable {
    let id = UUID()
    let module: ModuleID
    let title: String
    var text = ""
    /// Only the start of it fits what the model can read.
    var cut = false
    /// Why Ask can't read it, said before anything is asked.
    var problem: String?
    var isEphemeral = false

    /// Everything attached to a question shares this much.
    static let budget = 5500
    static let most = 4
    static let largestFile = 32 * 1024 * 1024
    static let noFile = "Ask can’t read this kind of file."
    static let noPhoto = "Ask can’t see pictures, and found no words in this one."
    static let noWords = "Ask found no words in this."

    static func make(module: ModuleID, title: String, text: String, isEphemeral: Bool = false,
                     empty: String = noWords) -> AskAttachment {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var made = AskAttachment(module: module, title: title, isEphemeral: isEphemeral)
        if words.isEmpty {
            made.problem = empty
        } else {
            made.text = String(words.prefix(budget))
            made.cut = words.count > budget
        }
        return made
    }

    static func unreadable(_ module: ModuleID, _ title: String, _ problem: String = noFile) -> AskAttachment {
        var made = AskAttachment(module: module, title: title)
        made.problem = problem
        return made
    }

    /// Text, PDFs and the words in a picture. Read here, and nothing is copied or kept.
    static func file(_ url: URL) async -> AskAttachment {
        await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = url.lastPathComponent
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? UTType(filenameExtension: url.pathExtension) ?? .data
            if type.conforms(to: .pdf) {
                guard let document = PDFDocument(url: url), !document.isLocked else { return unreadable(.reader, name) }
                var text = ""
                for page in 0..<document.pageCount where text.count <= budget {
                    text += (document.page(at: page)?.string ?? "") + "\n"
                }
                return make(module: .reader, title: name, text: text)
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if type.conforms(to: .image) {
                guard size <= largestFile, let data = try? Data(contentsOf: url) else { return unreadable(.photos, name, noPhoto) }
                return make(module: .photos, title: name, text: words(in: data), empty: noPhoto)
            }
            let isText = type.conforms(to: .text) || ["md", "markdown", "log", "gpx"].contains(url.pathExtension.lowercased())
            // Rich text is markup that would read as noise.
            guard isText, !type.conforms(to: .rtf), let handle = try? FileHandle(forReadingFrom: url) else {
                return unreadable(.reader, name)
            }
            defer { try? handle.close() }
            // A little past the budget, so a long file is known to be cut without reading all of it.
            let data = (try? handle.read(upToCount: budget * 4 + 4)) ?? Data()
            var made = make(module: .reader, title: name, text: String(decoding: data, as: UTF8.self))
            if size > data.count { made.cut = true }
            return made
        }.value
    }

    static func photo(_ data: Data) async -> AskAttachment {
        await Task.detached { make(module: .photos, title: "Photo", text: words(in: data), empty: noPhoto) }.value
    }

    /// Apple's on-device text reading.
    private static func words(in data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 3000,
              ] as CFDictionary) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// The attachments as the one thing the model is asked about.
    static func material(_ attached: [AskAttachment]) -> (item: AIContextItem, cut: Bool) {
        let share = budget / max(1, attached.count)
        let cut = attached.contains { $0.cut || $0.text.count > share }
        let body = attached.map { "\($0.title):\n\($0.text.prefix(share))" }.joined(separator: "\n\n")
        return (AIContextItem(id: "attached", module: attached.first?.module ?? .reader,
                              title: attached.map(\.title).joined(separator: ", "), body: body,
                              metadata: cut ? ["partial": "1"] : [:],
                              isEphemeral: attached.contains(where: \.isEphemeral)), cut)
    }
}

extension AIModel {
    /// What the person can pick from Reader, Calendar or Tasks. Only their eyes see the list: nothing in it
    /// reaches the model, and no access is turned on. Journal and linked mail stay as they're set.
    func attachable(_ module: ModuleID) async -> [AIContextItem]? {
        guard let bridge, let grant = oneLook(module) else { return nil }
        let access = AIReadAccess(grant: grant, mailGrant: grants[.mail])
        let items = try? await bridge.fetchItems(for: module, limit: 50, access: access)
        return items?.filter { $0.module == module }
    }

    /// The one picked thing, read now for the one question.
    func attachment(for picked: AIContextItem) async -> AskAttachment {
        let module = picked.module
        var item = picked
        if module == .reader, let bridge, let grant = oneLook(module) {
            let one = AIAskContext(id: picked.id, module: module)
            let access = AIReadAccess(grant: grant, oneTimeSelection: one, mailGrant: grants[.mail])
            do {
                guard let found = try await bridge.fetchItem(one, access: access), found.id == picked.id else {
                    return .unreadable(module, picked.title, "This isn’t there anymore.")
                }
                item = found
            } catch {
                return .unreadable(module, picked.title, "Ask can’t read this.")
            }
        }
        var lines = [item.title]
        if module == .calendar, let date = item.date {
            lines.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        lines += [item.detail, item.body]
        var made = AskAttachment.make(module: module, title: item.title,
                                      text: lines.filter { !$0.isEmpty }.joined(separator: "\n"),
                                      isEphemeral: item.isEphemeral == true)
        if item.metadata["partial"] == "1" { made.cut = true }
        return made
    }

    /// The name of what a sheet was opened over. Nothing is read for it without access that's already on.
    func title(of about: AIAskContext) async -> String? { await thing(about)?.title }

    /// The thing Ask was opened over, when it may already read it, and whether it's a PDF.
    func thing(_ about: AIAskContext) async -> (title: String, isPDF: Bool)? {
        guard about.isItem, !about.isEphemeral, let bridge, let grant = grants[about.module], grant.read else { return nil }
        let access = AIReadAccess(grant: grant, mailGrant: grants[.mail])
        guard let item = try? await bridge.fetchItem(about, access: access), item.id == about.id,
              grants[about.module]?.read == true else { return nil }
        return (AISecretRedactor.redact(item.title), AskClaims.page(item) != nil)
    }

    private func oneLook(_ module: ModuleID) -> AIAccessGrant? {
        var grant = grants[module]
        grant?.read = true
        grant?.propose = false
        return grant
    }
}
