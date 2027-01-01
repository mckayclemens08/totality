import SwiftUI
import TotalityCore
import TotalityUI

/// People's Recent calls card, under the search box, in the same glass card and rows as the list below it
/// (owner, 2026-12-04: Contacts and Calls in one module, in Contacts' layout). Each call has a round button
/// that calls back; a missed call reads in the warning colour.
struct RecentCallsCard: View {
    let model: ContactsModel
    var limit = 3
    var onSeeAll: (() -> Void)? = nil

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                SectionLetter(text: "Recent calls")
                Spacer(minLength: 0)
                if let onSeeAll, !model.calls.isEmpty {
                    Button(action: onSeeAll) {
                        Text("See all")
                            .font(Typeface.caption.weight(.medium))
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(TextPress())
                    .accessibilityLabel(model.calls.count == 1 ? "See all calls" : "See all \(model.calls.count) calls")
                }
            }
            .padding(.bottom, Space.s1)
            if model.calls.isEmpty {
                Text(model.canCall ? "No calls yet" : "Sign in to Messages to make a voice call.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s2)
            } else {
                ForEach(model.calls.prefix(limit)) { call in
                    CallRow(model: model, call: call)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// One call: the face, the name, what happened and when, and Call back.
struct CallRow: View {
    let model: ContactsModel
    let call: CallRecord
    var compact = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        HStack(spacing: compact ? Space.s2 : Space.s3) {
            PersonFace(photo: model.photo(forCaller: call.name), name: call.name, diameter: compact ? Space.s6 : Space.s6 + Space.s1)
            VStack(alignment: .leading, spacing: 0) {
                Text(call.name)
                    .font(compact ? Typeface.tileRow.weight(.semibold) : Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(!compact && typeSize.isAccessibilitySize ? 2 : 1)
                Text(call.detail(now: Date(), calendar: model.calendar))
                    .font((compact ? Typeface.tileDetail : Typeface.caption).weight(call.isMissed ? .semibold : .regular))
                    .foregroundStyle(call.isMissed ? theme.danger.color : theme.textSecondary.color)
                    .lineLimit(!compact && typeSize.isAccessibilitySize ? 2 : 1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            HeaderPill("Call \(call.name)", systemImage: "phone", iconOnly: true) {
                model.onCallBack?(call)
            }
            .disabled(!model.canCall || model.onCallBack == nil)
        }
        .frame(minHeight: compact ? Space.s6 + Space.s1 : Space.s7 + Space.s1)
    }
}

extension ContactsModel {
    /// The photo of the card whose name matches a caller's, if there's one.
    func photo(forCaller name: String) -> Data? {
        live.first { $0.shownName == name }?.photo
    }
}
