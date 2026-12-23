import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// A folder in Google Drive, linked or inside a linked one.
struct DriveLocation: Hashable {
    let account: String
    let folderID: String
    let name: String
}

extension DriveEntry {
    /// What the Reader calls this kind of file.
    var typeName: String {
        switch mime {
        case DriveEntry.folderMime: "Folder"
        case DriveEntry.googleDocMime: "Google Doc"
        case "application/vnd.google-apps.spreadsheet": "Google Sheet"
        case "application/vnd.google-apps.presentation": "Google Slides"
        case "application/pdf": "PDF"
        case ReadableText.epubMime: "EPUB"
        case ReadableText.wordMime: "Word"
        case "text/markdown", "text/x-markdown": "Markdown"
        case _ where mime.hasPrefix("text/"): "Text"
        case _ where mime.hasPrefix("image/"): "Image"
        default: "File"
        }
    }

    var systemImage: String {
        switch typeName {
        case "Folder": "folder"
        case "Google Doc", "Markdown", "Text": "doc.text"
        case "PDF": "doc.richtext"
        case "EPUB": "book.closed"
        case "Word": "doc.plaintext"
        case "Image": "photo"
        case "Google Sheet": "tablecells"
        case "Google Slides": "rectangle.on.rectangle"
        default: "doc"
        }
    }

    /// The quiet line under a name: kind, size, and when it last changed in Drive.
    var detail: String {
        var parts = [typeName]
        if let size, !isFolder { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if let modifiedAt { parts.append(modifiedAt.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " · ")
    }
}

/// One Drive folder's contents, as kept on the device, brought up to date from Google as it opens.
struct DriveFolderView: View {
    let location: DriveLocation
    let drive: DriveModel

    private var theme: Theme { .current }
    private var listing: DriveListing? { drive.listing(location.folderID, account: location.account) }
    private var problem: DriveProblem? { drive.problem(location.folderID, account: location.account) }

    private var needsConnecting: Bool { drive.needsConnecting(location.account) }

    var body: some View {
        content
            .background(Backdrop())
            .pushedHeader(location.name)
            .refreshable { await drive.refresh(location.folderID, account: location.account) }
            .task(id: needsConnecting || drive.signInUnreadable) {
                guard !needsConnecting, !drive.signInUnreadable else { return }
                await drive.open(location.folderID, account: location.account)
            }
    }

    @ViewBuilder private var content: some View {
        if drive.signInUnreadable {
            VStack(spacing: Space.s4) {
                ReaderMessage(
                    systemImage: "exclamationmark.lock", title: "Couldn't read your Google sign-in",
                    detail: "This device couldn't read your Google sign-in just now. It's still here, so try again."
                )
                DriveRetryButton(drive: drive)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if needsConnecting {
            VStack(spacing: Space.s4) {
                ReaderMessage(
                    systemImage: "person.crop.circle.badge.questionmark", title: "Connect to see",
                    detail: "This folder was linked on another device, with \(location.account). Connect that Google account on this one to see it. Your Google sign-in never leaves the device it's on."
                )
                DriveConnectButton(account: location.account, drive: drive)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let listing {
            List {
                header
                if let problem {
                    Label(problem.message, systemImage: "exclamationmark.triangle")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                        .bareListRow()
                }
                if listing.entries.isEmpty {
                    EmptyCard("This folder is empty in Google Drive", systemImage: "folder")
                        .bareListRow()
                }
                ForEach(Array(listing.entries.enumerated()), id: \.element.id) { index, entry in
                    row(entry)
                        .glassGroupRow(GlassGroupPosition(index: index, count: listing.entries.count))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        } else if let problem {
            ReaderMessage(systemImage: "exclamationmark.icloud", title: "This folder didn't open", detail: problem.message) {
                Task { await drive.refresh(location.folderID, account: location.account) }
            }
        } else {
            ProgressView("Reading from Google Drive")
                .font(Typeface.callout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        Label("\(DriveModel.label). \(location.account)", systemImage: "lock.open")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
            .bareListRow()
    }

    @ViewBuilder private func row(_ entry: DriveEntry) -> some View {
        if entry.isFolder {
            NavigationLink(value: ReaderRoute.drive(DriveLocation(account: location.account, folderID: entry.id, name: entry.name))) {
                DriveEntryRow(entry: entry)
            }
        } else {
            NavigationLink(value: ReaderRoute.driveFile(DriveFileRoute(location: location, entry: entry))) {
                DriveEntryRow(entry: entry)
            }
        }
    }
}

struct DriveEntryRow: View {
    let entry: DriveEntry

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Image(systemName: entry.systemImage)
                .foregroundStyle(entry.isFolder ? theme.accent.color : theme.textSecondary.color)
                .font(Typeface.body).fixedIcon()
                .frame(width: Space.s5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(entry.name)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                Text(entry.detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Space.s1)
        .accessibilityElement(children: .combine)
    }
}

/// The linked folders, at the top of the Reader.
struct DriveLinksSection: View {
    let drive: DriveModel

    var body: some View {
        let theme = Theme.current
        let count = drive.links.count + drive.elsewhere.count
        ForEach(Array(drive.links.enumerated()), id: \.element.id) { index, link in
            NavigationLink(value: ReaderRoute.drive(DriveLocation(account: link.account, folderID: link.folderID, name: link.name))) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    DriveLinkRow(link: link)
                    if let problem = drive.problem(link.folderID, account: link.account), !problem.isPassing {
                        Text(problem.message)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.danger.color)
                    } else if drive.needsAllowing.contains(link.account) {
                        Text(DriveProblem.notAllowed.message)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.danger.color)
                    }
                }
            }
            .glassGroupRow(GlassGroupPosition(index: index, count: count))
        }
        ForEach(Array(drive.elsewhere.enumerated()), id: \.element.id) { index, link in
            NavigationLink(value: ReaderRoute.drive(DriveLocation(account: link.account, folderID: link.folderID, name: link.name))) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    DriveLinkRow(link: link)
                    Text("Connect to see")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .glassGroupRow(GlassGroupPosition(index: drive.links.count + index, count: count))
        }
    }
}

/// Starts the usual Google sign-in for one account, for folders linked on another device.
/// Reads the Google sign-ins again, for when the Keychain couldn't be read. Never offers to connect.
struct DriveRetryButton: View {
    let drive: DriveModel

    var body: some View {
        // A solid pill with text in the accent's own on-colour; a system prominent button put white on white
        // in dark mode (2026-12-03).
        HeaderPill("Try again", isProminent: true) {
            Task { await drive.load() }
        }
    }
}

struct DriveConnectButton: View {
    let account: String
    let drive: DriveModel
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        VStack(spacing: Space.s2) {
            if drive.isConnecting {
                ProgressView()
            } else {
                HeaderPill("Connect \(account)", isProminent: true, expands: true) {
                    Task { await connect() }
                }
            }
            if let problem = drive.problem {
                Text(problem)
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.danger.color)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, Space.s4)
    }

    private func connect() async {
        let session = webAuthenticationSession
        _ = await drive.connect(account) { page, scheme in
            try await session.authenticate(using: page, callbackURLScheme: scheme, preferredBrowserSession: .shared)
        }
    }
}
