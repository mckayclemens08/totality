import SwiftUI
import TotalityUI

/// A writer's articles by mail, as a row of a Follow menu. A menu's rows run no tasks, so whoever shows the
/// menu loads `subscribed`; until it's known (or on a server without it) there's no row.
struct ArticleMailMenuItem: View {
    let model: SocialModel
    let handle: String
    @Binding var subscribed: Bool?

    var body: some View {
        if let current = subscribed {
            Button(current ? "Unsubscribe" : "Get articles by mail", systemImage: "envelope") {
                Task {
                    do { subscribed = try await model.articleSubscription(handle, subscribe: !current) }
                    catch { model.notice = SocialModel.message(error) }
                }
            }
        }
    }
}

/// The Follow menu in an article's header.
struct ArticleFollowMenu: View {
    let model: SocialModel
    let handle: String
    @State private var subscribed: Bool?

    var body: some View {
        let following = model.follows(handle)
        let requested = !following && model.outgoingRequests.contains(handle)
        Menu {
            Button(following ? "Unfollow \(Handle.display(handle))" : requested ? "Cancel request" : "Follow \(Handle.display(handle))",
                   systemImage: following || requested ? "xmark" : "plus") {
                Task { _ = await model.setFollowing(!following && !requested, handle) }
            }
            ArticleMailMenuItem(model: model, handle: handle, subscribed: $subscribed)
        } label: {
            let prominent = !following && !requested
            Text(following ? "Following" : requested ? "Requested" : "Follow")
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(prominent ? Theme.current.accentOn.color : Theme.current.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .frame(minHeight: Metric.headerButton)
                .background { if prominent { Capsule().fill(Theme.current.accent.color) } }
                .neumorphic(.subtle, in: Capsule())
        }
        .menuIndicator(.hidden)
        .task(id: handle) { subscribed = try? await model.articleSubscription(handle) }
    }
}
