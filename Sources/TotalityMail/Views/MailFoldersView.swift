import SwiftUI
import TotalityUI

/// Every place mail can be, with the person's own folders after the built-in ones.
struct MailFoldersView: View {
    let model: MailModel
    let onChoose: () -> Void

    @State private var naming: FolderName?
    @State private var typed = ""
    @State private var removing: MailOwnFolder?
    @State private var editingSignature = false
    @State private var editingOutside = false
    @State private var undoSendDelay: MailUndoSendDelay = MailUndoSendDelay.current()

    private struct FolderName: Identifiable {
        let id = UUID()
        var folder: MailOwnFolder?
    }

    private func systemImage(_ place: MailPlace) -> String {
        switch place {
        case .folder(.inbox): "tray"
        case .starred: "star"
        case .folder(.sent): "paperplane"
        case .folder(.drafts): "doc"
        case .folder(.archive): "archivebox"
        case .folder(.spam): "exclamationmark.octagon"
        case .folder(.trash): "trash"
        case .folder(.own): "folder"
        case .outside(_, "CATEGORY_SOCIAL"): "person.2"
        case .outside(_, "CATEGORY_PROMOTIONS"): "tag"
        case .outside(_, "CATEGORY_UPDATES"): "info.circle"
        case .outside(_, "CATEGORY_FORUMS"): "bubble.left.and.bubble.right"
        case .outside: "folder"
        }
    }

    private func ownFolder(_ place: MailPlace) -> MailOwnFolder? {
        guard case .folder(.own(let id)) = place else { return nil }
        return model.mailbox.settings.folders.first { $0.id == id }
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s1) {
                if !model.mailbox.address.isEmpty {
                    AddressLine("Your address", address: model.mailbox.address)
                        .padding(.horizontal, Space.s3)
                        .padding(.bottom, Space.s2)
                }
                ForEach(model.mailbox.places, id: \.self) { place in
                    row(place)
                }
                ForEach(model.mailbox.outsidePlaces, id: \.self) { group in
                    Text(group.account.address)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, Space.s3)
                        .padding(.top, Space.s3)
                    ForEach(group.labels, id: \.self) { label in
                        row(.outside(group.account.id, label.id))
                    }
                }
                Button {
                    typed = ""
                    naming = FolderName()
                } label: {
                    Label("New folder", systemImage: "folder.badge.plus")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.accent.color)
                        .padding(Space.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    editingSignature = true
                } label: {
                    Label("Signature", systemImage: "signature")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(Space.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack(spacing: Space.s3) {
                    Label("Undo send", systemImage: "arrow.uturn.backward")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer(minLength: 0)
                    Picker("Undo send", selection: $undoSendDelay) {
                        ForEach(MailUndoSendDelay.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .onChange(of: undoSendDelay) { _, next in
                        MailUndoSendDelay.save(next)
                    }
                }
                .padding(.horizontal, Space.s3)
                .padding(.vertical, Space.s2)
                if model.outside != nil {
                    Button {
                        editingOutside = true
                    } label: {
                        Label("Outside accounts", systemImage: "person.crop.circle.badge.plus")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .padding(Space.s3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(Space.s3)
        }
        .background(Backdrop())
        .sheet(isPresented: $editingSignature) {
            MailSignatureView(model: model) { editingSignature = false }
                #if os(macOS)
                .frame(minWidth: Space.s8 * 6, minHeight: Space.s8 * 5)
                #endif
        }
        .sheet(isPresented: $editingOutside) {
            if let outside = model.outside {
                OutsideAccountsView(model: outside) { editingOutside = false }
                    #if os(macOS)
                    .frame(minWidth: Space.s8 * 7, minHeight: Space.s8 * 7)
                    #endif
            }
        }
        .alert(naming?.folder == nil ? "New folder" : "Rename folder", isPresented: isNaming) {
            TextField("Folder name", text: $typed)
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove \(removing?.name ?? "this folder")?", isPresented: isRemoving, titleVisibility: .visible, presenting: removing) { folder in
            Button("Remove folder", role: .destructive) {
                Task { await model.remove(folder) }
            }
        } message: { _ in
            Text("Its mail moves to Archive, so nothing is lost.")
        }
    }

    private var isNaming: Binding<Bool> {
        Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
    }

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private func save() {
        let name = typed
        let folder = naming?.folder
        Task {
            if let folder {
                await model.rename(folder, to: name)
            } else {
                await model.addFolder(named: name)
            }
        }
    }

    private func row(_ place: MailPlace) -> some View {
        let theme = Theme.current
        let isCurrent = model.place == place
        let unread = model.mailbox.unreadCount(in: place)
        return Button {
            model.place = place
            onChoose()
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage(place))
                    .font(Typeface.body)
                    .foregroundStyle(isCurrent ? theme.accent.color : theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s5)
                    .accessibilityHidden(true)
                Text(model.mailbox.name(of: place))
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if unread > 0 {
                    Text("\(unread)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("\(unread) unread")
                }
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .selectionWash(isCurrent, in: RoundedRectangle(cornerRadius: Radius.sm))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .contextMenu {
            if let folder = ownFolder(place) {
                Button("Rename", systemImage: "pencil") {
                    typed = folder.name
                    naming = FolderName(folder: folder)
                }
                Button("Remove folder", systemImage: "folder.badge.minus", role: .destructive) { removing = folder }
            }
        }
    }
}

/// The signature under new messages. It's a setting, so it's sealed and syncs with the rest.
struct MailSignatureView: View {
    let model: MailModel
    let onDone: () -> Void

    @State private var signatures: [String: String] = [:]

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    signatureField(nil)
                    ForEach(model.mailbox.senders, id: \.id) { sender in
                        signatureField(sender)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s4)
            .background(Backdrop())
            .sheetHeader("Signature", close: "Cancel", onClose: onDone) {
                HeaderPill("Save", isProminent: true) {
                    let values = signatures
                    let senders = model.mailbox.senders
                    Task {
                        if let value = values[""] { await model.setSignature(value) }
                        for sender in senders {
                            if let value = values[sender.address.lowercased()] {
                                await model.setSignature(value, for: sender)
                            }
                        }
                    }
                    onDone()
                }
            }
        }
        .tint(theme.accent.color)
    }

    private func signatureField(_ sender: OutsideAccountLabel?) -> some View {
        let key = sender?.address.lowercased() ?? ""
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(sender?.address ?? model.mailbox.address).font(Typeface.callout)
            WritingBox("Signature", text: Binding(
                get: { signatures[key] ?? model.mailbox.settings.signature(for: sender) },
                set: { signatures[key] = $0 }
            ))
        }
    }
}
