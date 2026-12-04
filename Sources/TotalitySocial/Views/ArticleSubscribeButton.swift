import SwiftUI
import TotalityUI

struct ArticleSubscribeButton: View {
    let model: SocialModel
    let handle: String
    @State private var subscribed: Bool?
    @State private var updating = false
    @State private var failed = false

    var body: some View {
        Group {
            if let subscribed {
                Button(subscribed ? "Unsubscribe" : "Subscribe", systemImage: subscribed ? "checkmark" : "envelope.badge") {
                    updating = true
                    Task {
                        defer { updating = false }
                        do {
                            self.subscribed = try await model.articleSubscription(handle, subscribe: !subscribed)
                            failed = false
                        } catch { failed = true }
                    }
                }
                .buttonStyle(.bordered)
                .tint(Theme.current.accent.color)
                .disabled(updating)
            }
            if failed {
                Text("The subscription couldn’t be updated.").font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        }
        .task(id: handle) { subscribed = try? await model.articleSubscription(handle) }
    }
}
