import SwiftUI
import TotalityCore
import TotalityUI

/// A written question waiting for this person (mockup screen 11).
struct UpdateRequestCard: View {
    let job: UpdateJob
    let isBusy: Bool
    let onReview: () -> Void
    let onDecline: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                PersonFace(photo: nil, name: job.author, diameter: Metric.headerButton)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("@\(job.author)").font(Typeface.callout.weight(.semibold)).foregroundStyle(theme.textPrimary.color)
                    Text("Update").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            Text(job.question).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
            Text(UpdateText.privacy(job.author))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill("Review reply", isProminent: true, expands: true, action: onReview).disabled(isBusy)
            HeaderPill("Decline", expands: true, action: onDecline).disabled(isBusy)
        }
        .itemCard()
    }
}

enum UpdateText {
    static func privacy(_ author: String) -> String { "Your reply goes only to @\(author) in an encrypted one-to-one Messages chat. Other group members don’t see it. Your documents stay private." }
}

/// Write the reply, then approve it (mockup screens 11–12). Nothing leaves the phone before Approve and send.
struct UpdateReplySheet: View {
    let model: GroupsModel
    let group: Group
    let job: UpdateJob
    let onDone: () -> Void
    @State private var text = ""
    @State private var reviewing = false
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(reviewing ? "Send reply" : "Reply", backTitle: reviewing ? "Edit reply" : "Cancel", onBack: {
                if reviewing { reviewing = false } else if !sending { onDone() }
            }) {
                if !reviewing {
                    HeaderPill("Review", isProminent: true) { reviewing = true }
                        .disabled(words.isEmpty || words.count > AgentPost.maxReply)
                }
            }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("@\(job.author) asked").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        Text(job.question).font(Typeface.headline)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
                    if reviewing { approval } else { editor }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .interactiveDismissDisabled(sending || !words.isEmpty)
        .onAppear { focused = true }
    }

    private var editor: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            TextField("", text: $text, prompt: Text("Your reply").foregroundStyle(theme.textTertiary.color), axis: .vertical)
                .font(Typeface.body)
                .lineLimit(4...12)
                .focused($focused)
                .raisedField()
            Text(UpdateText.privacy(job.author)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
        .itemCard()
    }

    private var approval: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Send to @\(job.author)?").font(Typeface.headline)
            Text(words).font(Typeface.body)
            Text("From @\(model.ownUsername ?? "you") · \(group.name)")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill(sending ? "Sending…" : "Approve and send", isProminent: true, expands: true) {
                Task { await send() }
            }
            .disabled(sending)
            HeaderPill("Don’t send", expands: true) { onDone() }.disabled(sending)
        }
        .itemCard()
    }

    private func send() async {
        sending = true
        defer { sending = false }
        do {
            problem = nil
            try await model.reply(to: job, with: words, in: group)
            onDone()
        } catch {
            problem = GroupsModel.describe(error)
        }
    }
}

/// Ask a few people a written question, then approve it.
struct NewUpdateSheet: View {
    init(model: GroupsModel, group: Group, question: String = "", people: Set<String> = [], onDone: @escaping () -> Void) {
        self.model = model
        self.group = group
        self.onDone = onDone
        _question = State(initialValue: question)
        _people = State(initialValue: people)
    }

    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var question = ""
    @State private var people: Set<String> = []
    @State private var reviewing = false
    @State private var sending = false
    @State private var problem: String?

    private var others: [GroupMember] {
        group.members.filter { !$0.isInvited && $0.role >= .member && $0.username != model.ownUsername }
            .sorted { $0.username < $1.username }
    }

    private var chosen: [String] { others.map(\.username).filter { people.contains($0) } }
    private var words: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(reviewing ? "Review request" : "Ask for an update", backTitle: reviewing ? "Edit" : "Cancel", onBack: {
                if reviewing { reviewing = false } else if !sending { onDone() }
            }) {
                if !reviewing {
                    HeaderPill("Review request", isProminent: true) { reviewing = true }
                        .disabled(words.isEmpty || words.count > AgentPost.maxQuestion || chosen.isEmpty)
                }
            }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    if reviewing { review } else { form }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .interactiveDismissDisabled(sending)
    }

    private var form: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Question").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                TextField("", text: $question, prompt: Text("What changed this week?").foregroundStyle(theme.textTertiary.color),
                          axis: .vertical)
                    .font(Typeface.headline)
                    .raisedField()
            }
            .itemCard()
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Ask").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                if others.isEmpty {
                    Text("No one else is in \(group.name) yet").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
                ForEach(others) { member in
                    Toggle(isOn: Binding(get: { people.contains(member.username) }, set: { on in
                        if on { people.insert(member.username) } else { people.remove(member.username) }
                    })) {
                        HStack(spacing: Space.s3) {
                            PersonFace(photo: nil, name: member.username, diameter: Metric.headerButton)
                            Text("@\(member.username)").font(Typeface.callout)
                        }
                    }
                    .disabled(!people.contains(member.username) && people.count >= AgentPost.maxPeople)
                }
            }
            .font(Typeface.body)
            .itemCard()
        }
    }

    private var review: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Send to \(chosen.map { "@\($0)" }.joined(separator: ", "))?").font(Typeface.headline)
            Text(words).font(Typeface.body)
            Text("Each person writes and approves their own reply. Replies close in 7 days.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill(sending ? "Sending…" : "Approve and send", isProminent: true, expands: true) {
                Task { await send() }
            }
            .disabled(sending)
        }
        .itemCard()
    }

    private func send() async {
        sending = true
        defer { sending = false }
        do {
            problem = nil
            try await model.askForUpdate(words, people: chosen, in: group)
            onDone()
        } catch {
            problem = GroupsModel.describe(error)
        }
    }
}

/// The replies to a question this person asked.
struct UpdateJobSheet: View {
    let model: GroupsModel
    let group: Group
    let id: UUID
    let onClose: () -> Void
    @State private var problem: String?
    @State private var cancelling = false

    private var job: UpdateJob? { model.agentBoards[group.room]?.updates[id] }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Update", backTitle: "Done", onBack: onClose) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    if let job {
                        Text(job.question).font(Typeface.title)
                        Text("\(job.to.filter { job.hasAnswered($0) }.count) of \(job.to.count) replies")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        ForEach(job.to, id: \.self) { person in
                            VStack(alignment: .leading, spacing: Space.s2) {
                                HStack(spacing: Space.s3) {
                                    PersonFace(photo: nil, name: person, diameter: Metric.headerButton)
                                    Text("@\(person)").font(Typeface.callout.weight(.semibold))
                                }
                                if let answer = job.answers[person] {
                                    Text(answer).font(Typeface.body).textSelection(.enabled)
                                } else {
                                    if model.deliveryFailed(job.id, to: person, in: group) {
                                        AgentRetryButton(model: model, group: group, id: job.id, name: person)
                                    } else {
                                        Text(job.declined.contains(person) ? "Declined" : job.isOpen(at: Date()) ? "No reply yet" : "No reply")
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .itemCard()
                        }
                        if job.isOpen(at: Date()), !job.waiting.isEmpty {
                            HeaderPill(cancelling ? "Stopping…" : "Stop asking", expands: true) {
                                Task { await cancel(job) }
                            }
                            .disabled(cancelling)
                        }
                    } else {
                        Text("This update isn’t available").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }

    private func cancel(_ job: UpdateJob) async {
        cancelling = true
        defer { cancelling = false }
        do {
            try await model.cancelUpdate(job, in: group)
            onClose()
        } catch {
            problem = GroupsModel.describe(error)
        }
    }
}
