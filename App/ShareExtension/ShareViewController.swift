import SwiftUI
import TotalityCore
import TotalityMessages
import TotalityUI
import UIKit
import UniformTypeIdentifiers

/// Totality in Safari's share sheet: post the page to a group channel after approving it, or keep it for
/// Reader. Nothing leaves the iPhone until Post is tapped.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        BundledFonts.register()
        Task { @MainActor in
            let page = await Self.page(from: extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            // Reader needs only the signed-in account; posting also needs Messages connected for it.
            let account = SharedContainer.signedInAccount
            let messages = SharedContainer.account
            let model = SafariShareModel(
                page: page, account: account, handoff: ShareHandoff.shared,
                poster: account != nil && messages == account ? MatrixSharePoster(account: messages!) : nil
            )
            let host = UIHostingController(rootView: SafariShareView(model: model) { [weak self] in
                self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            } onFinish: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            })
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    /// The page's address and title, and any words selected on it.
    private static func page(from items: [NSExtensionItem]) async -> SharedPage {
        var url: URL?
        var text: String?
        var title = items.first?.attributedContentText?.string ?? items.first?.attributedTitle?.string ?? ""
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if url == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let found = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               ["http", "https"].contains(found.scheme?.lowercased() ?? "") {
                url = found
            } else if text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let found = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                if let link = URL(string: found.trimmingCharacters(in: .whitespacesAndNewlines)), ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
                    if url == nil { url = link }
                } else {
                    text = found
                }
            }
        }
        if title == text { title = "" }
        return SharedPage(url: url, title: String(title.prefix(200)), selection: text.map { String($0.prefix(4000)) })
    }
}
