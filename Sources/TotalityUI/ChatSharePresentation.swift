import SwiftUI
import TotalityCore

public typealias ChatSharePresenter = @MainActor @Sendable (ShareRequest, Bool) -> AnyView

private struct ChatSharePresenterKey: EnvironmentKey {
    static let defaultValue: ChatSharePresenter? = nil
}

extension EnvironmentValues {
    public var chatSharePresenter: ChatSharePresenter? {
        get { self[ChatSharePresenterKey.self] }
        set { self[ChatSharePresenterKey.self] = newValue }
    }
}

extension View {
    public func chatShareSheet(item: Binding<ShareRequest?>, asDraft: Bool = false) -> some View {
        modifier(ChatSharePresentation(item: item, asDraft: asDraft))
    }
}

private struct ChatSharePresentation: ViewModifier {
    @Binding var item: ShareRequest?
    let asDraft: Bool
    @Environment(\.chatSharePresenter) private var presenter

    func body(content: Content) -> some View {
        content.sheet(item: $item) { request in
            presenter?(request, asDraft)
                .presentationDetents([.large])
        }
    }
}
