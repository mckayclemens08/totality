import SwiftUI
import TotalityCore
import TotalityUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A file in a linked Drive folder, as the Reader opens it.
struct DriveFileRoute: Hashable {
    let location: DriveLocation
    let entry: DriveEntry
}

/// Opens a Drive file in the Reader's own viewers, from the sealed copy on the device or straight from
/// Google. PDFs, EPUBs, Word files, text and Markdown open as they do in the Reader, Listen included;
/// Google Docs come as Markdown, and Sheets and Slides as PDF. Text and Markdown can be edited and saved
/// back to Drive. Word files and Google Docs are read-only, and Import makes a Totality doc to edit.
struct DriveFileView: View {
    let route: DriveFileRoute
    let model: ReaderModel

    private enum Phase {
        case loading
        case ready(ReaderItem, DriveOpenedFile)
        case failed(String)
    }

    @State private var phase = Phase.loading
    @State private var editing = false
    @State private var importing = false
    @State private var notice: String?

    private var place: some View {
        Label(DriveModel.label, systemImage: "lock.open")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView(route.entry.size.map { $0 > 2_000_000 } == true ? "Downloading from Google Drive" : "Opening")
                    .font(Typeface.callout)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(DrivePageHeader(title: route.entry.name, place: place))
            case .failed(let message):
                ReaderMessage(systemImage: "exclamationmark.icloud", title: "This file didn't open", detail: message)
                    .modifier(DrivePageHeader(title: route.entry.name, place: place))
            case .ready(let item, let file):
                if item.mime?.hasPrefix("image/") == true {
                    DriveImage(data: file.data)
                        .modifier(DrivePageHeader(title: item.displayTitle, place: place))
                } else {
                    ReaderItemView(item: item, model: model, extraActions: AnyView(driveActions(file)), banner: AnyView(place))
                        .environment(\.askTotality, nil)
                        // A saved change is a new version, so the viewer reads it again.
                        .id(file.version ?? "")
                }
            }
        }
        .background(Backdrop())
        .sheet(isPresented: $editing) {
            if case .ready(_, let file) = phase, let drive = model.drive {
                DriveTextEditor(file: file, drive: drive) { saved in
                    Task { await show(saved) }
                }
            }
        }
        .alert("Google Drive", isPresented: noticeShown) {
            Button("OK", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
        .task(id: route) { await open() }
        .onChange(of: model.drive?.fileUpdates[GoogleDrive.key(route.location.account, route.entry.id)]) {
            // A newer version came in the background. The open editor keeps what's being typed.
            guard !editing else { return }
            Task { await open() }
        }
        .onChange(of: model.drive?.openedGeneration) {
            // Whoever's here changed, or the folder was unlinked: what this showed goes too.
            editing = false
            phase = .failed("This file was closed. Open it again from its folder.")
        }
    }

    @ViewBuilder private func driveActions(_ file: DriveOpenedFile) -> some View {
        if file.entry.isEditableText {
            Button("Edit", systemImage: "pencil") { editing = true }
        }
        Button(importing ? "Importing…" : "Import to Reader", systemImage: "square.and.arrow.down") {
            Task { await importToReader(file) }
        }
        .disabled(importing)
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
    }

    private func open() async {
        guard let drive = model.drive else {
            phase = .failed(DriveProblem.notSetUp.message)
            return
        }
        do {
            let opened = try await drive.openFile(route.entry, in: route.location.folderID, account: route.location.account)
            phase = .ready(opened.item, opened.file)
        } catch is CancellationError {
        } catch let error as ReaderError {
            phase = .failed(error == .notReadable ? "The Reader can't show this kind of file yet. It's still in Google Drive." : error.message)
        } catch {
            phase = .failed(DriveProblem.from(error).message)
        }
    }

    private func show(_ saved: DriveOpenedFile) async {
        guard let drive = model.drive, let item = try? await drive.hold(saved) else { return }
        phase = .ready(item, saved)
    }

    private func importToReader(_ file: DriveOpenedFile) async {
        guard let drive = model.drive else { return }
        importing = true
        defer { importing = false }
        do {
            let item = try await drive.importToReader(file)
            await model.load()
            notice = "\(item.displayTitle) is now in your Reader, encrypted, and uses your Totality storage. The original stays in Google Drive."
        } catch let error as ReaderError {
            notice = error == .tooLarge ? "Files up to 5 GB can be imported. This one stays in Google Drive." : error.message
        } catch {
            notice = "This couldn't be imported. Try again."
        }
    }
}

/// The header of a Drive file that isn't open as a page of its own: still loading, not opened, or a picture.
private struct DrivePageHeader<Place: View>: ViewModifier {
    let title: String
    let place: Place
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.pageHeader(onBack: { dismiss() }) {
            VStack(alignment: .leading, spacing: Space.s2) {
                PageBar(onBack: { dismiss() }) { PageBarTitle(title) } trailing: { EmptyView() }
                place
            }
        }
    }
}

/// Changes a Drive text or Markdown file in the writing editor, and saves it back as a new Drive revision.
/// If Drive's copy changed meanwhile, it stops and asks: keep both, or use this version.
struct DriveTextEditor: View {
    let file: DriveOpenedFile
    /// Nil only for the in-memory photography route.
    let drive: DriveModel?
    let onSaved: (DriveOpenedFile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editor = WritingEditorController()
    @State private var loadedRevision: Int?
    @State private var isSaving = false
    @State private var conflict = false
    @State private var reviewing = false
    @State private var failure: String?
    @State private var discarding = false
    /// Drive's newest version saved from here, when typing went on while it uploaded.
    @State private var latest: DriveOpenedFile?

    private var hasChanges: Bool {
        loadedRevision.map { editor.revision != $0 || editor.hasPendingTyping } ?? false
    }

    var body: some View {
        NavigationStack {
            page
                .sheet(isPresented: $reviewing) {
                    DriveVersions(file: latest ?? file, drive: drive, mine: editor.text) { choice, remote in
                        reviewing = false
                        switch choice {
                        case .both: Task { await keepBoth(remote: remote) }
                        case .mine: Task { await save(comparing: remote) }
                        case .drive:
                            onSaved(remote)
                            dismiss()
                        }
                    }
                }
                .confirmationDialog("Discard your changes?", isPresented: $discarding, titleVisibility: .visible) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                    Button("Keep Editing", role: .cancel) {}
                }
                .alert("Not saved", isPresented: failureShown) {
                    Button("Try again") { Task { await save() } }
                    Button("OK", role: .cancel) { failure = nil }
                } message: {
                    Text(failure ?? "")
                }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(hasChanges || isSaving)
        .onChange(of: drive?.fileUpdates[GoogleDrive.key(file.account, file.entry.id)]) {
            if hasChanges { conflict = true }
        }
        .task {
            await editor.start()
            editor.load(String(decoding: file.data, as: UTF8.self))
            loadedRevision = editor.revision
            #if DEBUG
            if drive == nil { conflict = true }
            #endif
        }
        .fullSheet()
    }

    private var page: some View {
        let theme = Theme.current
        return VStack(spacing: Space.s3) {
            PageBar(onBack: {
                guard !isSaving else { return }
                if hasChanges { discarding = true } else { dismiss() }
            }) {
                PageBarTitle(DriveModel.title(of: file.entry.name), detail: "Google Drive · Not end-to-end encrypted")
            } trailing: {
                if isSaving {
                    ProgressView()
                } else {
                    HeaderMenu("More", systemImage: "ellipsis") {
                        Button("Save", systemImage: "checkmark") { Task { await save() } }
                            .disabled(!hasChanges)
                        if conflict { Button("Two versions") { Task { await review() } } }
                    }
                }
            }
            .padding(.horizontal, Space.s4)
            if conflict {
                GlassGroup {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.gold.color)
                        VStack(alignment: .leading) {
                            Text("Changed in Drive too").font(Typeface.headline)
                            Text("Both copies are kept").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer()
                        HeaderPill("Look") { Task { await review() } }.disabled(isSaving)
                    }
                }
                .padding(.horizontal, Space.s4)
            }
            if case .failed(let reason) = editor.phase {
                ReaderMessage(systemImage: "exclamationmark.triangle", title: "The editor didn't open", detail: reason)
            } else {
                WritingEditorView(controller: editor, webView: editor.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay { if editor.phase == .starting { ProgressView() } }
                WritingBar(controller: editor, place: DriveText.isPlain(name: file.entry.name, mime: file.entry.mime) ? .plainFile : .doc)
            }
        }
        .padding(.top, Space.s2)
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private var failureShown: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    private func review() async {
        await editor.flush()
        reviewing = true
    }

    private func save(comparing reviewed: DriveOpenedFile? = nil) async {
        guard let drive else {
            dismiss()
            return
        }
        isSaving = true
        defer { isSaving = false }
        await editor.flush()
        let sent = editor.revision
        switch await drive.save(editor.text, over: reviewed ?? latest ?? file) {
        case .saved(let saved):
            conflict = false
            onSaved(saved)
            await editor.flush()
            if editor.revision == sent {
                dismiss()
            } else {
                // Typed more while it uploaded: stay open, with those words still to save.
                latest = saved
                loadedRevision = sent
            }
        case .changedInDrive:
            conflict = true
        case .failed(let message):
            failure = message
        }
    }

    private func keepBoth(remote: DriveOpenedFile) async {
        guard let drive else {
            dismiss()
            return
        }
        isSaving = true
        defer { isSaving = false }
        await editor.flush()
        let sent = editor.revision
        if let copy = await drive.saveCopy(editor.text, of: file) {
            onSaved(remote)
            await editor.flush()
            if editor.revision == sent {
                dismiss()
            } else {
                failure = "\(copy) was saved without what you typed while it uploaded. Save again to keep that too."
            }
        } else {
            failure = drive.problem ?? "Your copy wasn't saved to Google Drive."
            drive.problem = nil
        }
    }
}

/// A picture from Drive, fitted to the screen. It's decoded off the main thread, sharp enough to zoom.
struct DriveImage: View {
    @Environment(\.dismiss) private var dismiss
    let data: Data

    var body: some View {
        Zoomable(onClose: { dismiss() }) {
            DownsampledImage(data: data, maxPixels: 3072) {
                ReaderMessage(systemImage: "photo", title: "This picture didn't open", detail: "It may be damaged, or in a format this device can't show.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DriveVersions: View {
    enum Choice { case both, mine, drive }
    let file: DriveOpenedFile
    let drive: DriveModel?
    let mine: String
    let choose: (Choice, DriveOpenedFile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var remote: DriveOpenedFile?
    @State private var expanded: String?
    @State private var failure: String?
    @State private var confirm = false
    @State private var retry = 0
    @State private var reviewedAt = Date()

    var body: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader("Two versions", backTitle: "Back", onBack: { dismiss() }) { EmptyView() }
            PageScroll {
                VStack(spacing: Space.s4) {
                    Text("\(file.entry.name) changed on this iPhone and in Google Drive.")
                        .font(Typeface.callout).multilineTextAlignment(.center)
                        .foregroundStyle(Theme.current.textSecondary.color)
                    GlassGroup {
                        row("This iPhone", date: reviewedAt, text: mine)
                        RowLine()
                        if let remote {
                            row("Google Drive", date: remote.modifiedAt, text: String(decoding: remote.data, as: UTF8.self))
                        } else if let failure {
                            Text(failure).font(Typeface.callout)
                            HeaderPill("Try again") { retry += 1 }
                        } else {
                            ProgressView("Opening Google Drive…")
                        }
                    }
                }
            }
            if let remote {
                HeaderPill("Keep both", isProminent: true, expands: true) { choose(.both, remote) }
                HStack(spacing: Space.s2) {
                    HeaderPill("This iPhone’s", expands: true) { choose(.mine, remote) }
                    HeaderPill("Google Drive’s", expands: true) { confirm = true }
                }
                .confirmationDialog("Discard this iPhone’s changes?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Use Google Drive’s", role: .destructive) { choose(.drive, remote) }
                }
            }
        }
        .headerPageInsets()
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop())
        .task(id: retry) {
            failure = nil
            guard let drive else {
                #if DEBUG
                remote = DriveOpenedFile(entry: file.entry, account: file.account, folderID: file.folderID,
                                         data: Data("Gear, 1,200. Permits, 90. Cabin, 46 a head.".utf8),
                                         mime: file.mime, version: nil, modifiedAt: nil)
                #endif
                return
            }
            do { remote = try await drive.drive.reviewVersion(of: file) }
            catch { failure = DriveProblem.from(error).message }
        }
    }

    private func row(_ title: String, date: Date?, text: String) -> some View {
        Button { expanded = expanded == title ? nil : title } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                HStack {
                    Text(title).font(Typeface.headline)
                    Spacer()
                    Chevron()
                }
                if let date {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                }
                if expanded == title { Text(verbatim: text).font(Typeface.body) }
            }
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }
}
