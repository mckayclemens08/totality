import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// Reader, Add, Google Drive: pick a Google account, allow Drive with one tap, and tick the files and folders to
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
        .presentationDetents([.medium, .large])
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
                ForEach(Array(model.links.enumerated()), id: \.element.id) { index, link in
                    SwitchRow(link.name, detail: link.detail(multipleAccounts: model.accounts.count > 1),
                              isOn: Binding(get: { model.links.contains(link) }, set: { enabled in
                        if !enabled { unlinking = link }
                    }))
                    .accessibilityHint(link.account)
                    .overlay(alignment: .bottom) { RowLine() }
                    .glassGroupRow(GlassGroupPosition(index: index, count: model.links.count + model.accounts.count))
                }
                ForEach(Array(model.accounts.enumerated()), id: \.element.address) { index, account in
                    Button {
                        path.append(DriveRoute(account: account.address, place: .sharedWithMe))
                    } label: {
                        Text(model.accounts.count > 1 ? "Shared with me · \(account.address)" : "Shared with me")
                    }
                    .disabled(!account.allowsDrive)
                    .glassGroupRow(GlassGroupPosition(index: model.links.count + index, count: model.links.count + model.accounts.count))
                }
                Group {
                    SwitchRow("Keep offline", isOn: Binding(get: { model.keepOffline }, set: { enabled in
                        Task { await model.setKeepOffline(enabled) }
                    }))
                    .overlay(alignment: .bottom) { RowLine() }
                    .glassGroupRow(.first)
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
                            .glassGroupRow(GlassGroupPosition(index: index + 1, count: model.accounts.count + 2))
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Disconnect", systemImage: "person.crop.circle.badge.xmark", role: .destructive) { ask(account) }
                            }
                            .contextMenu {
                                Button("Disconnect", systemImage: "person.crop.circle.badge.xmark", role: .destructive) { ask(account) }
                            }
                        }
                        Button(model.accounts.isEmpty ? "Connect Google Drive" : "Add another account") { choose(nil) }
                            .glassGroupRow(.last)
                    }
                    ListNote(model.accounts.isEmpty ? DriveModel.explanation : "Google can read these files. They aren’t encrypted by Totality.")
                    if !model.links.isEmpty {
                        DisclosureGroup("Downloaded files") {
                            DriveCacheSection(model: model)
                        }
                        .bareListRow()
                    }
                }
            }
            .contentMargins(.top, model.problem == nil ? 0 : Space.s4, for: .scrollContent)
            .topScrollFade()
            .listStyle(.plain)
            .font(Typeface.body)
            .scrollContentBackground(.hidden)
            .confirmationDialog("Unlink from Reader?", isPresented: isUnlinking, titleVisibility: .visible, presenting: unlinking) { link in
                Button("Unlink", role: .destructive) { Task { await model.unlink(link) } }
            } message: { link in
                Text("\(link.name) stays in Google Drive.")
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
        var text = "Totality's access to this Google account is taken back at Google, and its linked files, folders and downloaded files leave this device. Nothing in Google Drive changes."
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

/// Link one file or folder, or browse a folder without linking it.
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
            if let problem = model.problem {
                Text(problem).foregroundStyle(theme.danger.color).bareListRow()
            }
            if place == .myDrive {
                NavigationLink(value: DriveRoute(account: account, place: .sharedWithMe)) {
                    Label("Shared with me", systemImage: "person.2")
                }
                .glassGroupRow(.only)
                ListNote("Signed in as \(account)")
            }
            ListHeading(place == .myDrive ? "My Drive" : "Files and folders")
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
                    Text(place == .sharedWithMe ? "Nothing has been shared with this account." : "There are no files or folders here.")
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
        HStack(spacing: Space.s3) {
            if folder.isFolder {
                Button {
                    path.append(DriveRoute(account: account, place: .folder(id: folder.id, name: folder.name)))
                } label: {
                    Label(folder.name, systemImage: "folder")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the files and folders inside")
            }
            let linked = Binding(get: { model.isLinked(folder, account: account) }, set: { enabled in
                Task { await model.setLinked(enabled, folder: folder, account: account) }
            })
            if folder.isFolder {
                Spacer(minLength: 0)
                Toggle("Link " + folder.name, isOn: linked).toggleStyle(GlassToggleStyle(showsLabel: false))
            } else {
                SwitchRow(folder.name, detail: "File", isOn: linked)
            }
        }
    }

    private func read() async {
        if case .ready = phase {} else { phase = .loading }
        do {
            phase = .ready(try await model.drive.choices(in: place, account: account))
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
        guard model.keepOffline else { return "Files stay in Google Drive. Turn on Keep offline to keep opened files here." }
        let used = model.cachedBytes.map { "Using \(Self.size($0)). " } ?? ""
        return used + "Files you open are kept here, encrypted with your key, so they open quickly and offline. "
            + "The ones opened longest ago go first once this is full. They stay in Google Drive either way."
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

#if DEBUG
/// Photography never uses the phone’s actual accounts or changes their settings.
struct DriveLinkSample: View {
    @Environment(\.dismiss) private var dismiss
    @State private var folder = true
    @State private var file = true
    @State private var offline = true

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Space.s4) {
                GlassGroup {
                    SwitchRow("Research", detail: "Folder, mixed into your library", isOn: $folder)
                    RowLine()
                    SwitchRow("Budget 2027", detail: "File", isOn: $file)
                    RowLine()
                    Text("Shared with me").frame(minHeight: Space.s7)
                }
                GlassGroup {
                    SwitchRow("Keep offline", isOn: $offline)
                    RowLine()
                    Text("Add another account").frame(minHeight: Space.s7)
                }
                Text("Google can read these files. They aren’t encrypted by Totality.")
                    .font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
            }
            .font(Typeface.tileRow.weight(.medium))
            .padding(Space.s4)
            .fitsItsSheet()
            .sheetHeader("Google Drive", onClose: { dismiss() })
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
