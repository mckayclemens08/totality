import SwiftUI
import TotalityCore
import TotalityUI

/// Ask's per-module access and its additional opt-ins for sensitive sources.
public struct AIAccessView: View {
    @Bindable private var model: AIModel
    private let onDone: () -> Void
    @State private var showingSensitiveAccess = false
    @State private var revokingSharing: AIGroupSharing?
    @State private var expanded: Set<String> = []

    /// Modules switched together, each with what turning the pair on allows. Every module keeps its own setting inside.
    private static let groups: [(name: String, modules: [(ModuleID, AIAccessMode)])] = [
        ("Mail & Messages", [(.mail, .act), (.messages, .act)]),
        ("Tasks & Calendar", [(.tasks, .act), (.calendar, .act)]),
        ("Reader & Groups", [(.reader, .read), (.groups, .read)]),
        ("Photos & Music", [(.photos, .read), (.player, .act)]),
        ("Health & Hiking", [(.health, .read), (.hiking, .read)]),
        ("Social & People", [(.social, .act), (.contacts, .act), (.calls, .read)]),
        ("Clock & Web", [(.clock, .act), (.web, .act)]),
        ("Weather & News", [(.weather, .read), (.news, .read)]),
    ]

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

    public init(model: AIModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Metric.tileGap) {
            ModuleHeader("Access", backTitle: showingSensitiveAccess ? "Back to Access" : "Back to Ask Totality", onBack: {
                if showingSensitiveAccess { showingSensitiveAccess = false }
                else { onDone() }
            })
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
                    if showingSensitiveAccess {
                        sensitiveAccess
                    } else {
                        moduleAccess(theme: theme)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s1 / 2)
                .padding(.bottom, Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .tint(theme.accent.color)
        .confirmationDialog("Stop sharing free/busy?", isPresented: Binding(
            get: { revokingSharing != nil }, set: { if !$0 { revokingSharing = nil } }
        ), titleVisibility: .visible, presenting: revokingSharing) { sharing in
            Button("Revoke access", role: .destructive) { model.revokeGroupSharing(sharing.id) }
            Button("Keep sharing", role: .cancel) {}
        } message: { sharing in
            Text("\(sharing.name) will need your permission for each new request.")
        }
    }

    @ViewBuilder private func moduleAccess(theme: Theme) -> some View {
        Text("Everything starts Off. Read lets Ask use allowed items. Act adds permission to propose changes. You can revoke access anytime.")
            .font(Typeface.body)
            .foregroundStyle(theme.textSecondary.color)
        Text(model.groupSharing.isEmpty
             ? "Send, post, pay, delete and share require individual approval. Account settings, passwords, keys and tokens are outside Ask’s access."
             : "Send, post, pay, delete and share require individual approval, except free/busy for the groups below. Account settings, passwords, keys and tokens are outside Ask’s access.")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)

        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s2) { accessControls }
            VStack(alignment: .leading, spacing: Space.s2) { accessControls }
        }

        ForEach(Self.groups, id: \.name) { group in
            groupRow(group.name, group.modules)
        }

        if !model.groupSharing.isEmpty {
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
    }

    @ViewBuilder private var accessControls: some View {
        HeaderPill("Sensitive access") { showingSensitiveAccess = true }
        revokeButton
    }

    @ViewBuilder private var sensitiveAccess: some View {
        ForEach([ModuleID.reader, .health, .mail], id: \.self) { module in
            if let grant = model.grants[module] {
                grantRow(grant) {
                    switch module {
                    case .reader:
                        sensitiveSwitch(.journal, "Journal Read", "Allow Ask to read Journal entries.")
                    case .health:
                        sensitiveSwitch(.appleHealth, "Apple Health Read",
                                        "Requires Apple Health permission for each data type. Ask uses these metrics on this iPhone.")
                    case .mail:
                        ForEach(model.outsideMailboxes) { mailbox in
                            sensitiveSwitch(.outsideMailbox(mailbox.id), mailbox.label, "Allow Ask to include this linked mailbox.")
                        }
                    default:
                        EmptyView()
                    }
                }
            }
        }
        revokeButton
    }

    private var revokeButton: some View {
        HeaderPill("Turn everything off") {
            Task { await model.turnEverythingOff() }
        }
        .disabled(model.isSavingAccess || model.canRetryGrantChange || (!model.hasAnyAccess && !model.accessSaveFailed))
    }

    /// Two or three modules under one switch. Opening it shows Off, Read and Act for each.
    @ViewBuilder private func groupRow(_ name: String, _ modules: [(ModuleID, AIAccessMode)]) -> some View {
        let theme = Theme.current
        let grants = modules.compactMap { self.grants[$0.0] }
        let isOn = grants.contains(where: \.isAnyGranted)
        let isOpen = expanded.contains(name)
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                Button {
                    if isOpen { expanded.remove(name) } else { expanded.insert(name) }
                } label: {
                    HStack(spacing: Space.s2) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(name).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                            Text(Self.summary(grants)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .accessibilityHint(isOpen ? "Hides each module" : "Shows each module")
                Toggle(isOn: Binding(
                    get: { isOn },
                    set: { on in
                        guard !isSample else { return }
                        Task { for (module, mode) in modules { await model.setAccessMode(module, to: on ? mode : .off) } }
                    }
                )) { EmptyView() }
                .toggleStyle(GlassToggleStyle())
                .fixedSize()
                .accessibilityLabel(name)
                .disabled(model.isSavingAccess || model.accessSaveFailed)
            }
            if isOpen {
                ForEach(grants) { grant in
                    grantRow(grant, isCard: false) {}
                }
            }
        }
        .itemCard()
    }

    /// "Read & propose" when every module matches, else each module's own setting.
    static func summary(_ grants: [AIAccessGrant]) -> String {
        guard let first = grants.first else { return "" }
        if grants.allSatisfy({ $0.mode == first.mode }) {
            return switch first.mode {
            case .off: "Off"
            case .read: "Read"
            case .act: AIAccessMode.act.title
            }
        }
        return grants.map { "\($0.name): \($0.mode.title)" }.joined(separator: " · ")
    }

    @ViewBuilder private func grantRow<Extra: View>(_ grant: AIAccessGrant, isCard: Bool = true, @ViewBuilder extra: () -> Extra) -> some View {
        let theme = Theme.current
        let row = VStack(alignment: .leading, spacing: Space.s2) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(grant.name)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text(usedLabel(grant))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            FilterPills(
                grant.supportsPropose ? AIAccessMode.allCases : [.off, .read],
                selection: Binding(
                    get: { grants[grant.module]?.mode ?? .off },
                    set: { mode in
                        guard !isSample else { return }
                        Task { await model.setAccessMode(grant.module, to: mode) }
                    }
                ),
                wraps: true
            ) { $0.title }
            .accessibilityLabel("\(grant.name) access")
            .disabled(model.isSavingAccess || model.accessSaveFailed)

            extra()
        }
        if isCard { row.itemCard() } else { row }
    }

    private func sensitiveSwitch(_ source: AISensitiveSource, _ title: String, _ detail: String) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Divider()
            Toggle(isOn: Binding(
                get: { model.grants[source.module]?.allows(source) == true },
                set: { enabled in Task { await model.setSensitiveSource(source, enabled: enabled) } }
            )) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .toggleStyle(GlassToggleStyle())
            .tint(theme.accent.color)
            .disabled(model.grants[source.module]?.read != true || model.isSavingAccess || model.accessSaveFailed)
        }
    }

    private func usedLabel(_ grant: AIAccessGrant) -> String {
        let used = grant.lastUsed.map { date in
            if Calendar.current.isDateInToday(date) {
                return "Last used Today at \(date.formatted(date: .omitted, time: .shortened))"
            }
            return "Last used \(date.formatted(date: .abbreviated, time: .shortened))"
        } ?? "Never used"
        return grant.supportsPropose ? used : "Read-only · \(used)"
    }
}
