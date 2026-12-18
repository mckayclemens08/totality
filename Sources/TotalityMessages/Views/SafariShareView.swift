import SwiftUI
import TotalityCore
import TotalityUI

/// The Safari share sheet's screens (app-wide mockup, screens 1–3).
public struct SafariShareView: View {
    @Bindable var model: SafariShareModel
    let onClose: () -> Void
    let onFinish: () -> Void

    /// `onClose` cancels the share; `onFinish` ends it once something was posted or saved.
    public init(model: SafariShareModel, onClose: @escaping () -> Void, onFinish: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        self.onFinish = onFinish
    }

    public var body: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader(title, backTitle: "Cancel", onBack: onClose) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    pageCard
                    if let problem = model.problem {
                        StateBanner(problem, systemImage: "exclamationmark.circle")
                    }
                    content
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s6)
            }
        }
        .padding(.top, Space.s3)
        .background(Backdrop())
        .onChange(of: model.step) { _, step in
            if case .finished = step {
                Task {
                    try? await Task.sleep(for: .milliseconds(900))
                    onFinish()
                }
            }
        }
    }

    private var title: String {
        switch model.step {
        case .noLink, .channels: "Choose a channel"
        case .approve, .accessLost: "Approve the post"
        case .finished: "Totality"
        }
    }

    private var pageCard: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(model.page.title.isEmpty ? model.page.host : model.page.title)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
            if !model.page.host.isEmpty {
                Text(model.page.host)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .noLink:
            EmptyCard("No link to save", systemImage: "link") {
                HeaderPill("Close") { onClose() }
            }
        case .channels:
            channels
        case .approve(let channel):
            approve(channel)
        case .accessLost(let channel):
            EmptyCard("You can’t post in #\(channel.name) now", systemImage: "lock", detail: "Your draft is still here.") {
                HeaderPill("Change channel") { model.changeChannel() }
                HeaderPill("Save link to Reader") { model.saveToReader() }
            }
        case .finished(let words):
            Label(words, systemImage: "checkmark.circle")
                .font(Typeface.headline)
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .itemCard()
        }
    }

    @ViewBuilder
    private var channels: some View {
        if !model.isSignedIn {
            EmptyCard("Sign in to Totality", systemImage: "person.crop.circle") {
                HeaderPill("Close") { onClose() }
            }
        } else if model.checking == .checking {
            LoadingCard("Choose a channel", status: "Checking channel access…")
        } else if model.checking == .failed {
            EmptyCard("Couldn’t check access", systemImage: "exclamationmark.triangle") {
                HeaderPill("Try again") { Task { await model.preview() } }
                HeaderPill("Change channel") { model.changeChannel() }
                HeaderPill("Save link to Reader") { model.saveToReader() }
            }
        } else if model.checking == .outOfDate {
            EmptyCard("Open Totality to update this channel", systemImage: "arrow.triangle.2.circlepath") {
                HeaderPill("Change channel") { model.changeChannel() }
                HeaderPill("Save link to Reader") { model.saveToReader() }
            }
        } else if model.channels.isEmpty || !model.canPostLink {
            EmptyCard("No channels available", systemImage: "number") {
                HeaderPill("Save to Reader", isProminent: true) { model.saveToReader() }
            }
        } else {
            VStack(alignment: .leading, spacing: Space.s3) {
                SearchBox("Find a channel", text: $model.query)
                ForEach(model.shown, id: \.group) { section in
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(section.group.uppercased())
                            .font(Typeface.tileLabel)
                            .tracking(Typeface.tileLabelTracking)
                            .foregroundStyle(Theme.current.textSecondary.color)
                        ForEach(section.channels) { channel in
                            channelRow(channel)
                        }
                    }
                }
                HStack(spacing: Space.s3) {
                    HeaderPill("Preview post", isProminent: true, expands: true) { Task { await model.preview() } }
                        .disabled(model.chosen == nil)
                    HeaderPill("Save privately to Reader", expands: true) { model.saveToReader() }
                }
            }
        }
    }

    private func channelRow(_ channel: ShareChannel) -> some View {
        let theme = Theme.current
        let isChosen = model.chosen == channel
        return Button { model.chosen = channel } label: {
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("#" + channel.name).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    Text(channel.members == 1 ? "1 member" : "\(channel.members) members")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer()
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChosen ? theme.accent.color : theme.textSecondary.color)
            }
            .itemCard()
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func approve(_ channel: ShareChannel) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            Text("Post this link?")
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("\(channel.group) · #\(channel.name)").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    Text(channel.members == 1 ? "1 member" : "\(channel.members) members")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer()
                HeaderPill("Change") { model.changeChannel() }
            }
            .itemCard()
            TextField("", text: $model.note, prompt: placeholder("Add a message"), axis: .vertical)
                .font(Typeface.body)
                .lineLimit(1...5)
                .raisedField()
            if let url = model.page.url {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(model.page.title.isEmpty ? model.page.host : model.page.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(url.absoluteString)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .itemCard()
            }
            Text("Everyone in #\(channel.name) can open this link. The message is end-to-end encrypted.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s3) {
                HeaderPill(model.posting ? "Posting…" : "Post to #\(channel.name)", isProminent: true, expands: true) {
                    Task { await model.post() }
                }
                .disabled(model.posting)
                HeaderPill("Back", expands: true) { model.changeChannel() }
            }
        }
    }
}
