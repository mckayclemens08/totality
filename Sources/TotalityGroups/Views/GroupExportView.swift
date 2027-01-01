import SwiftUI
import TotalityCore
import TotalityUI

/// Decrypted export (mockup screen 16): owners and admins save what they can read as one unencrypted zip.
/// The warning stays on screen through the save.
struct GroupExportView: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void

    @State private var includeDocs = true
    @State private var includeChat = true
    @State private var includeFiles = false
    @State private var phase: Phase = .choosing
    @State private var job: Task<Void, Never>?
    /// The export whose progress is shown; a cancelled one can't overwrite a newer one's.
    @State private var jobID: UUID?
    @State private var saving = false

    enum Phase: Equatable {
        case choosing
        case preparing(String, Double)
        case ready(GroupExportFile)
        case empty
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    content
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Export", onClose: { close() })
            .fileMover(isPresented: $saving, file: readyFile?.url) { result in
                if case .success = result {
                    GroupsModel.removeUnsavedExports()
                    onDone()
                }
            }
        }
        .onDisappear {
            job?.cancel()
            GroupsModel.removeUnsavedExports()
        }
    }

    private var readyFile: GroupExportFile? {
        if case .ready(let file) = phase { return file }
        return nil
    }

    @ViewBuilder
    private var content: some View {
        let theme = Theme.current
        switch phase {
        case .choosing:
            Text("This file isn’t encrypted. Anyone who gets it can read all of it.")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            VStack(spacing: Space.s3) {
                Toggle("Chats", isOn: $includeChat)
                Divider()
                Toggle("Docs", isOn: $includeDocs)
                Divider()
                Toggle("Files", isOn: Binding(get: { includeFiles && includeDocs }, set: { includeFiles = $0 }))
                    .disabled(!includeDocs)
            }
            .font(Typeface.body)
            .toggleStyle(GlassToggleStyle())
            .itemCard()
            HeaderPill("Make the file", isProminent: true, expands: true) { start() }
                .disabled(!includeDocs && !includeChat)
        case .preparing(let line, let fraction):
            VStack(alignment: .leading, spacing: Space.s3) {
                Text(line)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                ProgressView(value: fraction)
                    .tint(theme.accent.color)
            }
            .itemCard()
            warning
            cancelButton("Cancel export") {
                job?.cancel()
                jobID = nil
                phase = .choosing
            }
        case .ready(let file):
            HStack(spacing: Space.s3) {
                Image(systemName: "doc.zipper")
                    .font(Typeface.title)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(file.url.lastPathComponent)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Text("\(ByteCountFormatter.string(fromByteCount: file.byteCount, countStyle: .file)) · Not encrypted")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
            }
            .itemCard()
            .accessibilityElement(children: .combine)
            if !file.missing.isEmpty {
                StateBanner(
                    "Some content couldn’t be read",
                    systemImage: "exclamationmark.circle",
                    detail: file.missing.joined(separator: ", ")
                )
            }
            warning
            HeaderPill("Save to Files", isProminent: true, expands: true) { saving = true }
        case .empty:
            EmptyCard("Nothing to export", systemImage: "doc")
        case .failed(let message):
            ProblemCard("Couldn’t export", systemImage: "exclamationmark.triangle", detail: message) {
                HeaderPill("Try again", isProminent: true) { start() }
            }
        }
    }

    private var warning: some View {
        ExportWarning("zip file", extra: "Anyone with a copy can read it.")
        .itemCard()
    }

    private func cancelButton(_ title: String, action: @escaping () -> Void) -> some View {
        HeaderPill(title, expands: true, action: action)
    }


    private func start() {
        job?.cancel()
        let id = UUID()
        jobID = id
        phase = .preparing("Starting", 0)
        let live = model.group(group.room) ?? group
        let docs = includeDocs
        let chat = includeChat
        let files = includeFiles
        job = Task {
            do {
                let file = try await model.exportGroup(live, includeDocs: docs, includeChat: chat, includeFiles: files) { line, fraction in
                    guard jobID == id, case .preparing = phase else { return }
                    phase = .preparing(line, fraction)
                }
                guard jobID == id, !Task.isCancelled else { return }
                phase = .ready(file)
            } catch is CancellationError {
                // The export removed its own folder; nothing else to clear.
            } catch GroupExportError.nothingReadable {
                if jobID == id { phase = .empty }
            } catch {
                if jobID == id { phase = .failed(GroupsModel.describe(error)) }
            }
        }
    }

    private func close() {
        job?.cancel()
        GroupsModel.removeUnsavedExports()
        onDone()
    }
}
