import SwiftUI
import TotalityCore
import TotalityUI

/// "Two versions": each side, what it says when opened, and the choice (conflict mockup).
struct ConflictReviewSheet: View {
    let model: ReaderModel
    let copy: ReaderItem
    let onDone: () -> Void
    @State private var copyText: String?
    @State private var originalText: String?
    @State private var working = false
    @State private var failed = false
    @State private var opened: String?

    private var conflict: ReaderConflict? { copy.conflict }
    private var original: ReaderItem? { model.items.first { $0.id == conflict?.original } }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Two versions", backTitle: "Back", onBack: onDone) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(spacing: Space.s4) {
                    Text(Self.summary(title: model.conflictTitle(copy), conflict: conflict))
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(.center)
                    GlassGroup {
                        VStack(spacing: 0) {
                            ForEach(Array(versions.enumerated()), id: \.element.label) { index, version in
                                if index > 0 { RowLine() }
                                versionRow(version)
                            }
                        }
                    }
                    if failed {
                        StateBanner("That choice couldn't be saved. Both versions are still here. Try again.", systemImage: "exclamationmark.circle")
                    }
                }
            }
            .topScrollFade()
            VStack(spacing: Space.s3) {
                HeaderPill("Keep both", isProminent: true, expands: true) { choose(.keepBoth) }
                if let conflict {
                    let offlineIsCopy = conflict.copyIsOfflineEdit
                    HStack(spacing: Space.s3) {
                        if offlineIsCopy ? model.canKeepCopy(copy) : true {
                            HeaderPill(Self.button(Self.names(conflict).offline), expands: true) { choose(offlineIsCopy ? .keepCopy : .keepOriginal) }
                        }
                        if offlineIsCopy ? true : model.canKeepCopy(copy) {
                            HeaderPill(Self.button(Self.names(conflict).synced), expands: true) { choose(offlineIsCopy ? .keepOriginal : .keepCopy) }
                        }
                    }
                }
                Text("The version you don’t keep moves to Recently Deleted.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .disabled(working)
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .task(id: copy.id) {
            copyText = await preview(copy)
            if let original { originalText = await preview(original) }
        }
    }

    private struct Version { let label: String; let date: Date; let text: String? }

    /// What each side is called. The offline one may have been made here or on another device.
    static func names(_ conflict: ReaderConflict) -> (offline: String, synced: String) {
        conflict.offlineDevice == ReaderConflict.thisDevice ? ("This iPhone", "Synced copy") : ("Other device", "Synced copy")
    }

    static func button(_ name: String) -> String {
        switch name {
        case "This iPhone": "This iPhone’s"
        case "Other device": "The other device’s"
        default: "The synced one"
        }
    }

    static func summary(title: String, conflict: ReaderConflict?) -> String {
        let here = conflict?.offlineDevice == ReaderConflict.thisDevice
        return "\(title) changed on \(here ? "this iPhone" : "one device") and on another."
    }

    private func versionRow(_ version: Version) -> some View {
        let theme = Theme.current
        let isOpen = opened == version.label
        return Button { opened = isOpen ? nil : version.label } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                HStack {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(version.label).font(Typeface.headline)
                        Text(version.date.formatted(date: .abbreviated, time: .shortened))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: 0)
                    Chevron()
                }
                if isOpen { Text(version.text ?? "Opening…").font(Typeface.body).padding(.top, Space.s2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    private var versions: [Version] {
        guard let conflict else { return [] }
        let names = Self.names(conflict)
        let copyVersion = Version(label: conflict.copyIsOfflineEdit ? names.offline : names.synced,
                                  date: conflict.copyEditedAt, text: copyText)
        let originalVersion = Version(label: conflict.copyIsOfflineEdit ? names.synced : names.offline,
                                      date: conflict.originalEditedAt, text: originalText)
        return conflict.copyIsOfflineEdit ? [copyVersion, originalVersion] : [originalVersion, copyVersion]
    }

    private func preview(_ item: ReaderItem) async -> String {
        guard item.kind == .note else { return item.typeName }
        let text = (try? await model.loadNote(item.id)) ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Empty" : String(trimmed.prefix(600))
    }

    private func choose(_ choice: ReaderModel.ConflictChoice) {
        working = true
        failed = false
        Task {
            let done = await model.resolve(copy, choosing: choice)
            working = false
            if done { onDone() } else { failed = true }
        }
    }
}
