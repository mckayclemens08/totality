import SwiftUI

/// A page opened over the one under it, the whole screen, with its own back button. The Mac, where tests run,
/// has no full screen cover and shows a sheet.
extension View {
    public func pageCover(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                          @ViewBuilder content: @escaping () -> some View) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #else
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }

    public func pageCover<Item: Identifiable>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                              @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, onDismiss: onDismiss, content: content)
        #else
        sheet(item: item, onDismiss: onDismiss, content: content)
        #endif
    }
}
