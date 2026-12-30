import SwiftUI
import TotalityCore
import TotalityUI

/// Merge the account-wide list with addresses known only to this mailbox.
@MainActor
final class MailBlocks: BlockList {
    let model: MailModel
    let shared: (any BlockList)?

    init(model: MailModel, shared: (any BlockList)?) {
        self.model = model
        #if DEBUG
        if model.hasDebugMailbox { self.shared = nil; return }
        #endif
        self.shared = shared
    }

    func names() async throws -> [String] {
        let people = try await shared?.names() ?? []
        let senders = model.mailbox.settings.blockedSenders.map { MailAddress(address: $0).totalityName ?? $0 }
        return Set(people).union(senders).sorted()
    }

    func unblock(_ name: String) async throws {
        if name.contains("@") {
            await model.unblockAddress(name)
        } else {
            try await shared?.unblock(name)
            let matching = model.mailbox.settings.blockedSenders.filter { MailAddress(address: $0).totalityName == name }
            for key in matching { await model.unblockAddress(key) }
        }
    }

    func block(_ name: String, by account: String) async throws {
        guard let shared else { throw MailStoreError.unavailable }
        try await shared.block(name, by: account)
    }

    func extendFromMessages(_ name: String, by account: String) async throws {
        guard let shared else { throw MailStoreError.unavailable }
        try await shared.extendFromMessages(name, by: account)
    }
}

struct MailSettingsView: View {
    let model: MailModel
    let shared: (any BlockList)?
    let onClose: () -> Void
    @State private var accounts = false
    @State private var signature = false
    @State private var blocked = false
    @State private var count: Int?
    @State private var delay = MailUndoSendDelay.current()
    @State private var selection: MailDeliveryRow?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var blocks: MailBlocks { MailBlocks(model: model, shared: shared) }

    private var rows: [MailDeliveryRow] {
        if !model.lastDelivery.isEmpty { return model.lastDelivery }
        return model.mailbox.messages.filter { $0.marks.folder == .sent && !$0.isUnreadable }
            .sorted { $0.date > $1.date }.prefix(2).map { MailDeliveryRow(message: $0) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                GlassGroup {
                    Button { accounts = true } label: {
                        row("Accounts", "\(model.mailbox.outsideAccounts.count + 1) of 4")
                    }
                    RowLine()
                    Button { signature = true } label: {
                        row("Signature", model.mailbox.settings.signature)
                    }
                    RowLine()
                    Menu {
                        ForEach(MailUndoSendDelay.allCases) { option in
                            Button(option.label) {
                                delay = option
                                #if DEBUG
                                if model.hasDebugMailbox { return }
                                #endif
                                MailUndoSendDelay.save(option)
                            }
                        }
                    } label: { row("Undo Send", delay.label) }
                    RowLine()
                    Button { blocked = true } label: {
                        row("Blocked", count.map(String.init) ?? "…")
                    }
                    RowLine()
                    SwitchRow("Always load pictures", isOn: Binding(
                        get: { model.mailbox.settings.alwaysLoadPictures },
                        set: { value in Task { await model.setAlwaysLoadPictures(value) } }
                    ))
                    .font(Typeface.callout).frame(minHeight: Space.s7)
                    .accessibilityHint("For verified senders outside Spam. Loading tells them you opened it.")
                }
                if !rows.isEmpty {
                    GlassGroup {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, item in
                            if index > 0 { RowLine() }
                            Button { selection = item } label: { delivery(item) }
                        }
                    }
                }
            }
            .padding(Space.s4)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(Theme.current.textPrimary.color)
        .tint(Theme.current.accent.color)
        .sheetHeader("Mail settings", onClose: onClose)
        .presentationDetents([.height(Space.s8 * 7 + Space.s6), .large])
        .presentationDragIndicator(.visible)
        .onAppear { if isSample { delay = .ten } }
        .task(id: blocked) {
            if !blocked { count = try? await blocks.names().count }
        }
        .sheet(isPresented: $signature) { MailSignatureView(model: model) { signature = false } }
        .sheet(isPresented: $blocked) { BlockedPeopleSheet(blocks) { blocked = false } }
        .sheet(isPresented: $accounts) {
            if let outside = model.outside, !isSample {
                OutsideAccountsView(model: outside) { accounts = false }
            } else {
                ScrollView {
                    AddressLine("Your address", address: model.mailbox.address)
                    ForEach(model.mailbox.outsideAccounts, id: \.id) { account in
                        AddressLine(account.provider.name, address: account.address)
                    }
                }.padding(Space.s4).sheetHeader("Accounts", onClose: { accounts = false })
            }
        }
        .sheet(item: $selection) { item in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text(item.title).font(Typeface.headline)
                    Text(item.address).font(Typeface.callout)
                    Text(item.detail).font(Typeface.body)
                }.textSelection(.enabled).padding(Space.s4)
            }.sheetHeader("Delivery", onClose: { selection = nil })
        }
    }

    private var isSample: Bool {
        #if DEBUG
        model.hasDebugMailbox
        #else
        false
        #endif
    }

    private func row(_ title: String, _ value: String) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            Text(title).font(Typeface.callout).layoutPriority(1)
            if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s2) }
            Text(value).lineLimit(1).font(Typeface.homeMusicArtist).foregroundStyle(Theme.current.textSecondary.color)
        }.frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .leading).contentShape(Rectangle())
    }

    private func delivery(_ item: MailDeliveryRow) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: item.status == .failed ? "exclamationmark.triangle" : item.status == .waiting ? "clock" : "checkmark")
                .foregroundStyle(item.status == .failed ? theme.clay.color : item.status == .waiting ? theme.textSecondary.color : theme.pine.color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(item.title).font(Typeface.callout)
                Text(item.detail).font(Typeface.homeMusicArtist).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            if item.status == .failed { Image(systemName: "chevron.right").font(Typeface.caption) }
        }.frame(minHeight: Space.s8 - Space.s1).contentShape(Rectangle())
    }
}
