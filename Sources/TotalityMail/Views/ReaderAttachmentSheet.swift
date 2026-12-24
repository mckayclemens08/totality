import SwiftUI
import TotalityCore
import TotalityUI

struct ReaderAttachmentSheet: View {
    let composer: MailComposer
    @State private var isOpen = true

    var body: some View {
        ReaderFileSheet(
            "Attach from Reader", action: "Attach", source: composer.model.readerAttachments,
            tooLarge: "Whole encoded message exceeds limit",
            fits: { $0.fits(in: composer.readerAttachmentBudget($0)) }
        ) { item in
            try await composer.attachFromReader(item, stillSelected: { isOpen && !Task.isCancelled })
        }
        .onDisappear { isOpen = false }
    }
}
