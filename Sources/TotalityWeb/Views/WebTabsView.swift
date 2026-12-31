import SwiftUI
import TotalityUI

/// Every open tab, to switch to or close. Ordinary and private tabs are kept apart.
struct WebTabsView: View {
    let model: WebModel
    let onClose: () -> Void

    private enum Kind: CaseIterable {
        case ordinary, secret
    }

    @State private var kind: Kind

    init(model: WebModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        _kind = State(initialValue: model.current.isPrivate ? .secret : .ordinary)
    }

    private var shown: [WebTab] { model.tabs.filter { $0.isPrivate == (kind == .secret) } }

    var body: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader("Tabs", backTitle: "Back", onBack: onClose) {
                HeaderButton("New private tab", systemImage: "eye.slash") { add(isPrivate: true) }
                HeaderButton(kind == .secret ? "New private tab" : "New tab", systemImage: "plus") { add(isPrivate: kind == .secret) }
            }
            .keyboardShortcut(.cancelAction)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            FilterPills(Kind.allCases, selection: $kind) { $0 == .secret ? "Private" : "Tabs" }
                .padding(.horizontal, Space.s4)
            ScrollView {
                if shown.isEmpty {
                    EmptyCard("No private tabs", systemImage: "eye.slash", detail: WebCopy.privateTab)
                        .padding(Space.s4)
                } else {
                    LazyVGrid(columns: WebTabTile.columns, spacing: Space.s4) {
                        ForEach(shown) { tab in
                            WebTabTile(tab: tab, isCurrent: tab.id == model.currentID, onClose: { model.close(tab) }) {
                                model.select(tab)
                                onClose()
                            }
                        }
                    }
                    .padding(Space.s4)
                }
            }
        }
        .background(Backdrop())
        #if os(macOS)
        .frame(minWidth: Space.s8 * 8, minHeight: Space.s8 * 8)
        #endif
    }

    private func add(isPrivate: Bool) {
        model.newTab(isPrivate: isPrivate)
        onClose()
    }
}
