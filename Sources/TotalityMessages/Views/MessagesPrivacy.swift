import SwiftUI
import TotalityCore
import TotalityUI

/// Offered when someone's setting doesn't include you yet.
struct RequestOffer: View {
    let model: MessagesModel
    @State private var sending = false

    var body: some View {
        let theme = Theme.current
        if let username = model.needsRequest {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("@\(username) hasn't let you message them yet. Send a request, and you can chat once they accept.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                HStack(spacing: Space.s2) {
                    if sending {
                        ProgressView()
                    } else {
                        HeaderPill("Send request", isProminent: true) {
                            sending = true
                            Task {
                                await model.sendRequest()
                                sending = false
                            }
                        }
                    }
                    HeaderPill("Not now") { model.needsRequest = nil }
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
        } else if let username = model.sentRequestTo {
            HStack(spacing: Space.s3) {
                Text("Request sent. When @\(username) accepts, the chat opens here for you both.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                HeaderPill("OK") { model.sentRequestTo = nil }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
        }
    }
}
