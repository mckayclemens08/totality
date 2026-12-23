import SwiftUI
import TotalityCore
import TotalityUI

/// "This document changed while you were offline": both versions side by side, and the choice (screen 15).
struct ConflictReviewSheet: View {
    let model: ReaderModel
    let copy: ReaderItem
    let onDone: () -> Void
    @State private var copyText: String?
    @State private var originalText: String?
    @State private var working = false
    @State private var failed = false

    private var conflict: ReaderConflict? { copy.conflict }
    private var original: ReaderItem? { model.items.first { $0.id == conflict?.original } }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(model.conflictTitle(copy), backTitle: "Close", onBack: onDone) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("This document changed while you were offline.")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    ForEach(versions, id: \.label) { version in
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(version.label).font(Typeface.headline)
                            Text(version.date.formatted(date: .omitted, time: .shortened))
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                            Text(version.text ?? "Opening…")
                                .font(Typeface.body)
                                .lineLimit(8)
                                .padding(.top, Space.s1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                    if failed {
                        StateBanner("That choice couldn't be saved. Both versions are still here. Try again.", systemImage: "exclamationmark.circle")
                    }
                    HeaderPill("Keep both", isProminent: true, expands: true) { choose(.keepBoth) }
                    if let conflict {
                        let offlineIsCopy = conflict.copyIsOfflineEdit
                        if offlineIsCopy ? model.canKeepCopy(copy) : true {
                            HeaderPill("Use the offline version", expands: true) { choose(offlineIsCopy ? .keepCopy : .keepOriginal) }
                        }
                        if offlineIsCopy ? true : model.canKeepCopy(copy) {
                            HeaderPill("Use the synced version", expands: true) { choose(offlineIsCopy ? .keepOriginal : .keepCopy) }
                        }
                    }
                    Text("The version you don’t keep moves to Trash.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .disabled(working)
            }
            .topScrollFade()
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

    private var versions: [Version] {
        guard let conflict else { return [] }
        let copyVersion = Version(label: conflict.copyIsOfflineEdit ? conflict.offlineLabel : "Synced version",
                                  date: conflict.copyEditedAt, text: copyText)
        let originalVersion = Version(label: conflict.copyIsOfflineEdit ? "Synced version" : conflict.offlineLabel,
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
