import SwiftUI
import TotalityCore
import TotalityUI

/// This device's choice to hide like counts everywhere, on everyone's posts. It holds no content.
enum LikeCountsPreference {
    static let key = "social.hideLikeCounts"
}

/// Reporting a person, a post or a comment. Uses the shared `UnifiedReportSheet` (Ruling C5, GAP-60).
struct ReportSheet: View {
    let model: SocialModel
    let username: String
    let post: SocialPost?
    let comment: SocialComment?
    var backgroundKey: String? = nil
    let onClose: () -> Void

    private var target: ReportTargetKind {
        let handle = Handle.display(username)
        if comment != nil {
            return .comment(handle: handle, isEncrypted: post?.audience.isEncrypted == true)
        }
        if let post {
            return .post(handle: handle, isEncrypted: post.audience.isEncrypted)
        }
        return .person(handle: handle)
    }

    var body: some View {
        UnifiedReportSheet(
            target: target,
            onReport: { reason in
                await model.report(username, post: post, comment: comment, reason: reason)
            },
            onBlock: model.canBlock(username) ? { await model.blockAfterReport(username) } : nil,
            onClose: onClose
        )
    }
}

/// Lays pills out in rows, wrapping as they run out of room, so a row never pushes past the sheet's margins.
private struct ChipFlow: Layout {
    var spacing: CGFloat = Space.s2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// People asking to follow your private account.
struct FollowRequestsView: View {
    let model: SocialModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            ModuleHeader("Follow requests", backTitle: "Close", onBack: onClose)
            if model.followRequests.isEmpty {
                EmptyFeed(systemImage: "person.crop.circle.badge.checkmark", title: "No requests")
            }
            PageScroll {
                ScrollViewReader { proxy in
                    VStack(spacing: Space.s2) {
                        ForEach(model.followRequests, id: \.self) { name in
                            let isRequested = model.requestedFollowRequest == name
                            // A name too long for the row gets its own, with the answers under it.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: Space.s3) {
                                    person(name).fixedSize()
                                    Spacer(minLength: 0)
                                    answers(name, expands: false)
                                }
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    person(name)
                                    answers(name, expands: true)
                                }
                            }
                            .itemCard()
                            .overlay {
                                if isRequested {
                                    RoundedRectangle(cornerRadius: Radius.tile)
                                        .stroke(Theme.current.accent.color, lineWidth: 2)
                                }
                            }
                            .id(name)
                        }
                    }
                    .onChange(of: model.followRequests, initial: true) { _, list in
                        guard let target = model.requestedFollowRequest, list.contains(target) else { return }
                        withMotion(Motion.smooth) { proxy.scrollTo(target, anchor: .center) }
                    }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .background(Backdrop().ignoresSafeArea())
        .task { await model.loadFollowRequests() }
        .onDisappear { model.requestedFollowRequest = nil }
    }

    private func person(_ name: String) -> some View {
        HStack(spacing: Space.s3) {
            PersonFace(photo: model.photos[name], name: name, diameter: Space.s6)
            Text(Handle.display(name)).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color).lineLimit(1)
        }
        .frame(minHeight: Metric.headerButton)
    }

    private func answers(_ name: String, expands: Bool) -> some View {
        HStack(spacing: Space.s2) {
            HeaderPill("Decline", expands: expands) { Task { await model.answerRequest(name, approve: false) } }
            HeaderPill("Approve", isProminent: true, expands: expands) { Task { await model.answerRequest(name, approve: true) } }
        }
    }
}
