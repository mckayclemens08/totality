import SwiftUI
import TotalityCore
import TotalityUI

/// Ask's per-module access and its additional opt-ins for sensitive sources.
public struct AIAccessView: View {
    @Bindable private var model: AIModel
    private let onDone: () -> Void
    @State private var revokingSharing: AIGroupSharing?
    @State private var showingModel = false

    /// The order of the approved page, then every other part. Each part has its own row and its own setting.
    static let order: [ModuleID] = {
        let first: [ModuleID] = [.calendar, .messages, .mail, .tasks, .reader, .photos]
        return first + AIAccessGrant.defaultOrder.map(\.module).filter { !first.contains($0) }
    }()

    /// One part of the app as its row says it: how it's set, and what it can be set to.
    struct Row: Equatable, Identifiable {
        let id: ModuleID
        let name: String
        let value: String
        let choices: [AIAccessMode]
    }

    /// One of the sources asked for on their own. It can't be turned on until its part may be read.
    struct Separate: Equatable, Identifiable {
        let id: AISensitiveSource
        let title: String
        let isOn: Bool
        let isAvailable: Bool
    }

    static func rows(_ grants: [ModuleID: AIAccessGrant]) -> [Row] {
        order.compactMap { grants[$0] }.map {
            Row(id: $0.module, name: $0.name, value: $0.mode.title, choices: choices($0))
        }
    }

    static func choices(_ grant: AIAccessGrant) -> [AIAccessMode] {
        grant.supportsPropose ? AIAccessMode.allCases : [.off, .read]
    }

    static func separate(_ grants: [ModuleID: AIAccessGrant], mailboxes: [AIOutsideMailbox]) -> [Separate] {
        let sources: [(AISensitiveSource, String)] = [(.journal, "Journal"), (.appleHealth, "Apple Health")]
            + mailboxes.map { (.outsideMailbox($0.id), $0.label) }
        return sources.compactMap { source, title in
            grants[source.module].map {
                Separate(id: source, title: title, isOn: $0.allows(source), isAvailable: $0.read)
            }
        }
    }

    #if DEBUG
    /// Made-up grants for a picture. They're only drawn; nothing here reaches the real ones.
    @MainActor static var sampleGrants: [ModuleID: AIAccessGrant]?

    @MainActor static func useSampleGrants(_ on: Bool) {
        guard on else { sampleGrants = nil; return }
        let modes: [(ModuleID, String, AIAccessMode)] = [
            (.calendar, "Calendar", .act), (.messages, "Messages", .read), (.mail, "Mail", .off),
            (.tasks, "Tasks", .act), (.reader, "Reader", .read), (.photos, "Photos", .off),
        ]
        sampleGrants = Dictionary(uniqueKeysWithValues: modes.map { module, name, mode in
            (module, AIAccessGrant(module: module, name: name, read: mode != .off, propose: mode == .act))
        })
    }
    #endif

    private var isSample: Bool {
        #if DEBUG
        Self.sampleGrants != nil
        #else
        false
        #endif
    }

    private var grants: [ModuleID: AIAccessGrant] {
        #if DEBUG
        if let sample = Self.sampleGrants { return sample }
        #endif
        return model.grants
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    public init(model: AIModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Metric.tileGap) {
            ModuleHeader("What it can read", backTitle: "Back to Ask Totality", onBack: onDone)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)

            ScrollView {
                VStack(alignment: .leading, spacing: Metric.tileGap) {
                    if model.accessSaveFailed {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(model.canRetryGrantChange
                                 ? "Couldn’t save your access settings. Ask is paused until they’re saved."
                                 : "Couldn’t recover your access settings. Turn everything off to reset them.")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                            if model.canRetryGrantChange {
                                HeaderPill("Try again") { Task { await model.retryGrantChange() } }
                                    .disabled(model.isSavingAccess)
                            }
                        }
                        .itemCard()
                    }
                    parts
                    separateSources
                    if !model.groupSharing.isEmpty { sharingRows }
                    HeaderPill("Turn everything off", expands: true, isDestructive: true) {
                        guard !isSample else { return }
                        Task { await model.turnEverythingOff() }
                    }
                    .disabled(model.isSavingAccess || model.canRetryGrantChange || (!model.hasAnyAccess && !model.accessSaveFailed))
                    Group {
                        Text(model.groupSharing.isEmpty
                             ? "Send, post, pay, delete, share and call always ask you first."
                             : "Send, post, pay, delete, share and call always ask you first, except free/busy for the groups above.")
                        Text("Passwords and recovery keys are hidden before Ask sees anything.")
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    modelRows
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s1 / 2)
                .padding(.bottom, Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .tint(theme.accent.color)
        .sheet(isPresented: $showingModel) { AIModelView(model: model) { showingModel = false } }
        .confirmationDialog("Stop sharing free/busy?", isPresented: Binding(
            get: { revokingSharing != nil }, set: { if !$0 { revokingSharing = nil } }
        ), titleVisibility: .visible, presenting: revokingSharing) { sharing in
            Button("Revoke access", role: .destructive) { model.revokeGroupSharing(sharing.id) }
            Button("Keep sharing", role: .cancel) {}
        } message: { sharing in
            Text("\(sharing.name) will need your permission for each new request.")
        }
    }

    private var parts: some View {
        let shown = Self.rows(grants)
        return GlassGroup {
            ForEach(shown) { row in
                if row.id != shown.first?.id { RowLine() }
                partRow(row)
            }
        }
    }

    private func partRow(_ row: Row) -> some View {
        return Menu {
            Section(usedLabel(row.id)) {
                ForEach(row.choices, id: \.self) { mode in
                    Button(mode.title, systemImage: mode.systemImage) {
                        guard !isSample else { return }
                        Task { await model.setAccessMode(row.id, to: mode) }
                    }
                }
            }
        } label: {
            Self.partLabel(row, typeSize: typeSize)
        }
        .buttonStyle(SoftPress())
        .disabled(model.isSavingAccess || model.accessSaveFailed)
        .accessibilityLabel("\(row.name) access")
        .accessibilityValue(row.value)
    }

    static func partLabel(_ row: Row, typeSize: DynamicTypeSize) -> some View {
        let theme = Theme.current
        let mark = AIHomeView.mark(row.id)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s3))
        return layout {
            TileIconSquare(mark.icon, color: mark.color, size: Metric.groupFace)
            Text(row.name)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.value)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var separateSources: some View {
        let theme = Theme.current
        let sources = Self.separate(model.grants, mailboxes: model.outsideMailboxes)
        Text("Asked for separately")
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(theme.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
        GlassGroup {
            ForEach(sources) { source in
                if source.id != sources.first?.id { RowLine() }
                Toggle(isOn: Binding(
                    get: { source.isOn },
                    set: { enabled in
                        guard !isSample else { return }
                        Task { await model.setSensitiveSource(source.id, enabled: enabled) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(source.title).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                        if !source.isAvailable {
                            Text("\(model.grants[source.id.module]?.name ?? "") is off")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
                .toggleStyle(GlassToggleStyle())
                .padding(.vertical, Space.s2)
                .disabled(!source.isAvailable || model.isSavingAccess || model.accessSaveFailed)
            }
        }
    }

    @ViewBuilder private var sharingRows: some View {
        let theme = Theme.current
        Text("Always share free/busy")
            .font(Typeface.headline)
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
        ForEach(model.groupSharing) { sharing in
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(sharing.name).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                    Text("Free/busy · Since \(sharing.since.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                HeaderPill("Revoke") { revokingSharing = sharing }
            }
            .itemCard()
        }
        Text("Only free and busy times. No event names, locations, notes or guests.")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
    }

    @ViewBuilder private var modelRows: some View {
        let theme = Theme.current
        if let installed = model.installedModel {
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("Model on this iPhone").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                    Text(installed.sizeLabel).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HeaderPill("Remove") { Task { await model.removeLocalModel() } }
                    .disabled(isDownloading)
            }
            .itemCard()
        }
        HeaderPill("Model and privacy", systemImage: "cpu") { showingModel = true }
    }

    private var isDownloading: Bool {
        if case .downloading = model.localModelStatus { true } else { false }
    }

    private func usedLabel(_ module: ModuleID) -> String {
        guard let date = model.grants[module]?.lastUsed else { return "Never used" }
        if Calendar.current.isDateInToday(date) {
            return "Last used Today at \(date.formatted(date: .omitted, time: .shortened))"
        }
        return "Last used \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}
