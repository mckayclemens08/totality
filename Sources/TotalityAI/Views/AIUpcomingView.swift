import SwiftUI
import TotalityUI

/// What Ask has scheduled: reviews that come back as approval cards, and reply watches.
/// Each can be cancelled here; nothing in this list ever sends by itself.
struct AIUpcomingView: View {
    @Bindable var model: AIModel
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Upcoming", backTitle: "Close", onBack: onDone)
            .headerPageInsets()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        if !model.needsReview.isEmpty {
                            Text("Needs review").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                            ForEach(model.needsReview) { message in
                                if let proposal = message.proposal, let item = proposal.metadata["occurrence"] {
                                    Button {
                                        model.openReminder(item)
                                        onDone()
                                    } label: {
                                        row(icon: "bell", title: proposal.recipientOrTarget ?? proposal.title,
                                            detail: message.text + " · " + String(proposal.body.prefix(80)), cancel: nil)
                                    }
                                    .buttonStyle(SoftPress())
                                }
                            }
                        }
                        ForEach(model.schedules.reviews) { review in
                            row(icon: "bubble.left", title: review.title,
                                detail: reviewDetail(review), cancel: review.id)
                        }
                        ForEach(model.schedules.followUps.sorted { lhs, rhs in
                            lhs.id == model.requestedFollowUp && rhs.id != model.requestedFollowUp
                        }) { followUp in
                            let isRequested = followUp.id == model.requestedFollowUp
                            row(icon: "clock", title: "Check for \(followUp.senderName)’s reply",
                                detail: followUpDetail(followUp), cancel: followUp.status == .watching ? followUp.id : nil)
                                .overlay {
                                    if isRequested {
                                        RoundedRectangle(cornerRadius: Radius.tile)
                                            .stroke(theme.accent.color, lineWidth: 2)
                                    }
                                }
                                .id(followUp.id)
                        }
                        if model.needsReview.isEmpty && model.schedules.reviews.isEmpty && model.schedules.followUps.isEmpty {
                            EmptyCard("Nothing scheduled", systemImage: "bell")
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s4)
                }
                .onAppear {
                    if let target = model.requestedFollowUp {
                        withMotion(Motion.smooth) { proxy.scrollTo(target, anchor: .center) }
                    }
                }
            }
            .topScrollFade()
            .onDisappear {
                if model.requestedFollowUp != nil { model.requestedReminder = nil }
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .presentationBackground { Backdrop() }
    }

    private func row(icon: String, title: String, detail: String, cancel: UUID?) -> some View {
        let theme = Theme.current
        return HStack(alignment: .top, spacing: Space.s3) {
            Image(systemName: icon)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let cancel {
                HeaderPill("Cancel") { Task { try? await model.cancelSchedule(cancel) } }
            }
        }
        .padding(Metric.tileGap)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
        .accessibilityElement(children: .combine)
    }

    private func reviewDetail(_ review: AIScheduledReview) -> String {
        let next = review.upcoming(after: Date(), count: 1).first
        let when = next.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Waiting in Ask"
        return review.repeatsWeekly ? "Next \(when) · Every week, reviewed each time" : "\(when) · Once"
    }

    private func followUpDetail(_ followUp: AIFollowUp) -> String {
        let by = followUp.deadline.formatted(date: .abbreviated, time: .shortened)
        switch followUp.status {
        case .watching: return "\(followUp.subject) · Alert if no reply by \(by)"
        case .replied: return "\(followUp.subject) · Replied"
        case .unknown: return "\(followUp.subject) · Couldn’t check by \(by)"
        case .noReply: return "\(followUp.subject) · No reply by \(by)"
        }
    }
}
