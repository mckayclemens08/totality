import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// Reader, Add, Google Drive: pick a Google account, allow Drive with one tap, and tick the folders to
/// link. It says first what Google holds and what Totality never sees.
struct DriveLinkSheet: View {
    let model: DriveModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var path: [DriveRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            DriveAccountsPage(model: model, path: $path, signIn: signIn) { dismiss() }
                .navigationDestination(for: DriveRoute.self) { route in
                    DriveChooserPage(model: model, account: route.account, place: route.place, path: $path)
                        .pushedHeader(route.place.title) {
                            HeaderPill("Done", isProminent: true) { dismiss() }
                        }
                }
        }
        .tint(Theme.current.accent.color)
        .task { await model.load() }
    }

    private var signIn: DriveModel.SignIn {
        let session = webAuthenticationSession
        return { page, scheme in
            try await session.authenticate(using: page, callbackURLScheme: scheme, preferredBrowserSession: .shared)
        }
    }
}

struct DriveRoute: Hashable {
    let account: String
    let place: DrivePlace
}

/// The first page: what's linked already, and the Google accounts to choose folders from.
private struct DriveAccountsPage: View {
    let model: DriveModel
    @Binding var path: [DriveRoute]
    let signIn: DriveModel.SignIn
    let onDone: () -> Void

    @State private var unlinking: DriveLink?
    @State private var disconnecting: DriveAccount?
    /// What else disconnecting `disconnecting` ends, found before the question is asked.
    @State private var alsoEnds: Set<GoogleUse> = []

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Google Drive", backTitle: "Close", onBack: onDone)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            List {
                if let problem = model.problem {
                    Text(problem)
                        .foregroundStyle(theme.danger.color)
                        .glassGroupRow(.only)
                }
                if !model.links.isEmpty {
                    Group {
                        ListHeading("Linked folders")
                        ForEach(Array(model.links.enumerated()), id: \.element.id) { index, link in
                            DriveLinkRow(link: link)
                                .glassGroupRow(GlassGroupPosition(index: index, count: model.links.count))
                                .swipeActions(allowsFullSwipe: false) {
                                    Button("Unlink", systemImage: "link.badge.minus", role: .destructive) { unlinking = link }
                                }
                                .contextMenu {
                                    Button("Unlink", systemImage: "link.badge.minus", role: .destructive) { unlinking = link }
                                }
                        }
                        ListNote("Unlinking only removes a folder from the Reader. Nothing in Google Drive changes.")
                    }
                    DriveCacheSection(model: model)
                }
                Group {
                    ListHeading("Link folders")
                    if model.isConnecting {
                        ProgressView("Connecting to Google…")
                            .glassGroupRow(.only)
                    } else if model.signInUnreadable {
                        Label(DriveModel.signInUnreadableMessage, systemImage: "exclamationmark.lock")
                            .foregroundStyle(theme.danger.color)
                            .glassGroupRow(.first)
                        HeaderPill("Try again") { Task { await model.load() } }
                            .glassGroupRow(.last)
                    } else {
                        ForEach(Array(model.accounts.enumerated()), id: \.element.address) { index, account in
                            Button {
                                choose(account.address)
                            } label: {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text("Choose from \(account.address)")
                                    if !account.allowsDrive {
                                        Text("Google asks once to allow Drive.")
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                            }
                            .glassGroupRow(GlassGroupPosition(index: index, count: model.accounts.count + 1))
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Disconnect", systemImage: "person.crop.circle.badge.xmark", role: .destructive) { ask(account) }
                            }
                            .contextMenu {
                                Button("Disconnect", systemImage: "person.crop.circle.badge.xmark", role: .destructive) { ask(account) }
                            }
                        }
                        ForEach(model.accounts, id: \.address) { account in
                            Button {
                                path.append(DriveRoute(account: account.address, place: .sharedWithMe))
                            } label: {
                                Text(model.accounts.count > 1 ? "Shared with me · \(account.address)" : "Shared with me")
                            }
                            .disabled(!account.allowsDrive)
                            .glassGroupRow(.middle)
                        }
                        Button(model.accounts.isEmpty ? "Connect Google Drive" : "Use Another Google Account") { choose(nil) }
                            .glassGroupRow(model.accounts.isEmpty ? .only : .last)
                    }
                    ListNote(DriveModel.explanation, systemImage: "lock.open")
                }
            }
            .contentMargins(.top, model.problem == nil ? 0 : Space.s4, for: .scrollContent)
            .topScrollFade()
            .listStyle(.plain)
            .font(Typeface.body)
            .scrollContentBackground(.hidden)
            .confirmationDialog("Unlink this folder?", isPresented: isUnlinking, titleVisibility: .visible, presenting: unlinking) { link in
                Button("Unlink", role: .destructive) { Task { await model.unlink(link) } }
            } message: { link in
                Text(link.name)
            }
        }
        .background(Backdrop())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .confirmationDialog(
            "Disconnect \(disconnecting?.address ?? "")?", isPresented: isDisconnecting, titleVisibility: .visible, presenting: disconnecting
        ) { account in
            Button("Disconnect", role: .destructive) {
                Task { await model.disconnect(account.address) }
            }
        } message: { _ in
            Text(Self.disconnectWording(alsoEnds: alsoEnds))
        }
    }

    private var isUnlinking: Binding<Bool> {
        Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } })
    }

    private var isDisconnecting: Binding<Bool> {
        Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } })
    }

    private func ask(_ account: DriveAccount) {
        Task {
            alsoEnds = await model.alsoEnds(account.address)
            disconnecting = account
        }
    }

    /// Says first everything disconnecting ends, because Google takes the whole account's access back.
    static func disconnectWording(alsoEnds: Set<GoogleUse>) -> String {
        let others = GoogleUse.allCases.filter(alsoEnds.contains).map(\.name)
        var text = "Totality's access to this Google account is taken back at Google, and its linked folders and downloaded files leave this device. Nothing in Google Drive changes."
        if !others.isEmpty {
            text += " It also ends \(ListFormatter.localizedString(byJoining: others)) in Totality for this account."
        }
        return text
    }

    private func choose(_ account: String?) {
        Task {
            if let address = await model.connect(account, signIn: signIn) {
                path = [DriveRoute(account: address, place: .myDrive)]
            }
        }
    }
}

/// A linked folder, with the honest label under its name.
struct DriveLinkRow: View {
    let link: DriveLink

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            DriveMark()
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(link.name)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                Text("\(link.account) · \(DriveModel.label)")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The mark that tells a Drive folder from one of the Reader's own: a folder with a cloud.
struct DriveMark: View {
    var body: some View {
        Image(systemName: "folder")
            .foregroundStyle(Theme.current.accent.color)
            .font(Typeface.body).fixedIcon()
            .frame(width: Space.s5)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "icloud.fill")
                    .font(Typeface.micro)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .offset(x: Space.s1, y: Space.s1)
            }
            .accessibilityLabel("Google Drive folder")
    }
}

/// One place in the person's Drive: its folders, each with a Link button and a way inside.
private struct DriveChooserPage: View {
    let model: DriveModel
    let account: String
    let place: DrivePlace
    @Binding var path: [DriveRoute]

    private enum Phase: Equatable {
        case loading
        case ready([DriveEntry])
        case failed(String)
    }

    @State private var phase = Phase.loading

    var body: some View {
        let theme = Theme.current
        List {
            if place == .myDrive {
                NavigationLink(value: DriveRoute(account: account, place: .sharedWithMe)) {
                    Label("Shared with me", systemImage: "person.2")
                }
                .glassGroupRow(.only)
                ListNote("Signed in as \(account)")
            }
            ListHeading(place == .myDrive ? "My Drive" : "Folders")
            Group {
                switch phase {
                case .loading:
                    ProgressView("Reading your Drive…")
                        .bareListRow()
                case .failed(let message):
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(message).foregroundStyle(theme.danger.color)
                        HeaderPill("Try again") { Task { await read() } }
                    }
                    .bareListRow()
                case .ready(let folders) where folders.isEmpty:
                    Text(place == .sharedWithMe ? "No one has shared a folder with this account." : "There are no folders here.")
                        .foregroundStyle(theme.textSecondary.color)
                        .bareListRow()
                case .ready(let folders):
                    ForEach(folders) { folder in
                        row(folder)
                            .glassGroupRow(GlassGroupPosition(folder, in: folders))
                    }
                }
            }
        }
        .contentMargins(.top, place == .myDrive ? Space.s4 : 0, for: .scrollContent)
        .listStyle(.plain)
        .font(Typeface.body)
        .scrollContentBackground(.hidden)
        .background(Backdrop())
        .refreshable { await read() }
        .task { await read() }
    }

    private func row(_ folder: DriveEntry) -> some View {
        let isLinked = model.isLinked(folder, account: account)
        return HStack(spacing: Space.s3) {
            Button {
                path.append(DriveRoute(account: account, place: .folder(id: folder.id, name: folder.name)))
            } label: {
                Label(folder.name, systemImage: "folder")
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the folders inside")
            Button(isLinked ? "Linked" : "Link", systemImage: isLinked ? "checkmark.circle.fill" : "plus.circle") {
                Task { await model.setLinked(!isLinked, folder: folder, account: account) }
            }
            .labelStyle(.iconOnly)
            .font(Typeface.title)
            .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
            .contentShape(Rectangle())
            .buttonStyle(.borderless)
            .accessibilityLabel(isLinked ? "Unlink \(folder.name)" : "Link \(folder.name)")
        }
    }

    private func read() async {
        if case .ready = phase {} else { phase = .loading }
        do {
            phase = .ready(try await model.folders(in: place, account: account))
        } catch is CancellationError {
        } catch {
            phase = .failed(DriveProblem.from(error).message)
        }
    }
}

/// How much opened Drive files may take on this device, and a way to clear them.
struct DriveCacheSection: View {
    let model: DriveModel

    var body: some View {
        Group {
            ListHeading("On this device")
            PickerRow("Keep up to", selection: limit) {
                ForEach(DriveCacheLimit.choices, id: \.self) { choice in
                    Text(Self.size(choice)).tag(choice)
                }
            }
            .glassGroupRow(.first)
            HeaderPill("Clear downloaded files", isDestructive: true) {
                Task { await model.clearCache() }
            }
            .disabled(model.cachedBytes == 0)
            .glassGroupRow(.last)
            ListNote(footer)
                .task { await model.readCacheSize() }
        }
    }

    private var limit: Binding<Int> {
        Binding(get: { model.cacheLimit }, set: { new in Task { await model.setCacheLimit(new) } })
    }

    private var footer: String {
        let used = model.cachedBytes.map { "Using \(Self.size($0)). " } ?? ""
        return used + "Files you open are kept here, encrypted with your key, so they open quickly and offline. "
            + "The ones opened longest ago go first once this is full. They stay in Google Drive either way."
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
