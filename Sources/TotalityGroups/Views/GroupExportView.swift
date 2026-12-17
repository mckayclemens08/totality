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

    private var scope: GroupExportScope { model.exportScope(of: model.group(group.room) ?? group) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    content
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Export group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { close() } } }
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
        Text(group.name)
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
            .padding(.horizontal, Space.s1)
        switch phase {
        case .choosing:
            VStack(spacing: Space.s2) {
                scopeRow("Documents", detail: count(scope.docs.count, "file"), systemImage: "doc.text", isOn: $includeDocs)
                scopeRow("Chat", detail: count(scope.channels.count, "channel"), systemImage: "bubble.left.and.bubble.right", isOn: $includeChat)
            }
            warning
            HeaderPill("Create decrypted file", isProminent: true, expands: true) { start() }
                .disabled(!includeDocs && !includeChat)
            cancelButton("Cancel") { close() }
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
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("Not encrypted")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("This phone decrypts the file. Anyone with a copy can read it. Save it somewhere private.")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }

    private func scopeRow(_ title: String, detail: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        let theme = Theme.current
        return Toggle(isOn: isOn) {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .toggleStyle(GlassToggleStyle())
        .itemCard()
    }

    private func cancelButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textPrimary.color)
            .frame(maxWidth: .infinity)
    }

    private func count(_ n: Int, _ noun: String) -> String {
        n == 1 ? "1 \(noun)" : "\(n) \(noun)s"
    }

    private func start() {
        job?.cancel()
        let id = UUID()
        jobID = id
        phase = .preparing("Starting", 0)
        let live = model.group(group.room) ?? group
        let docs = includeDocs
        let chat = includeChat
        job = Task {
            do {
                let file = try await model.exportGroup(live, includeDocs: docs, includeChat: chat) { line, fraction in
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
