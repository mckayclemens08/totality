import SwiftUI
import TotalityCore
import TotalityUI

/// Saved trails by collection, on their own page.
struct SavedTrailsView: View {
    let model: HikingModel
    let onBack: () -> Void
    let onOpen: (Trail) -> Void
    let onImport: () -> Void
    @State private var moving: Trail?
    @State private var pendingRemoval: Trail?
    @State private var newName = ""
    @State private var makingGroup = false
    @State private var managing: HikeGroup?
    @State private var renamedGroup = ""
    @State private var renamingGroup = false
    @State private var confirmsDeleteGroup = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Saved", backTitle: "Hiking", onBack: onBack) {
                HeaderMenu("Add", systemImage: "plus") {
                    Button("New collection", systemImage: "folder.badge.plus") { makingGroup = true }
                    Button("Bring in a GPX file", systemImage: "square.and.arrow.down", action: onImport)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if model.saved.isEmpty, model.groups.isEmpty {
                        HikingMessage(systemImage: "arrow.down.circle", title: "No saved trails")
                    }
                    ForEach(model.groups) { group in
                        header(group)
                        let trails = model.savedTrails(in: group.id)
                        if trails.isEmpty {
                            HikingMessage(systemImage: "folder", title: "Nothing in \(group.name) yet")
                        } else {
                            card(trails)
                        }
                    }
                    let loose = model.saved.filter { model.group(named: $0.groupID) == nil }
                    if !loose.isEmpty {
                        if !model.groups.isEmpty { SectionLabel("Not in a collection") }
                        card(loose)
                    }
                    if !model.saved.isEmpty {
                        Text(OverpassTrails.credit)
                            .font(Typeface.micro)
                            .foregroundStyle(Theme.current.textSecondary.color)
                    }
                }
                .padding(Space.s4)
            }
        }
        .background(Backdrop())
        .edgeSwipeBack(onBack)
        .sheet(item: $moving) { trail in
            MoveToGroupView(model: model, trail: trail) { moving = nil }
        }
        .confirmationDialog(
            pendingRemoval.map { "Remove “\($0.name)” from saved trails?" } ?? "Remove this saved trail?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible, presenting: pendingRemoval
        ) { trail in
            Button("Remove from saved", role: .destructive) { Task { await model.forget(trail) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New collection", isPresented: $makingGroup) {
            TextField("Name", text: $newName)
            Button("Create") {
                Task {
                    _ = await model.createGroup(named: newName)
                    newName = ""
                }
            }
            Button("Cancel", role: .cancel) { newName = "" }
        } message: {
            Text("Up to \(HikeGroup.maxNameLength) characters. Sealed with your key like the trails.")
        }
        .alert("Rename collection", isPresented: $renamingGroup) {
            TextField("Name", text: $renamedGroup)
            Button("Rename") {
                if let managing { Task { await model.renameGroup(managing, to: renamedGroup) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this collection?", isPresented: $confirmsDeleteGroup, titleVisibility: .visible) {
            Button("Delete collection", role: .destructive) {
                if let managing { Task { await model.deleteGroup(managing) } }
            }
        } message: {
            Text("Its trails stay saved. None are deleted.")
        }
    }

    private func header(_ group: HikeGroup) -> some View {
        HStack {
            SectionLabel(group.name)
            Spacer(minLength: Space.s2)
            HeaderMenu("Manage \(group.name)", systemImage: "ellipsis") {
                Button("Rename", systemImage: "pencil") {
                    managing = group
                    renamedGroup = group.name
                    renamingGroup = true
                }
                Button("Delete collection", systemImage: "trash", role: .destructive) {
                    managing = group
                    confirmsDeleteGroup = true
                }
            }
        }
    }

    private func card(_ trails: [Trail]) -> some View {
        GlassGroup {
            VStack(spacing: 0) {
                ForEach(trails) { trail in
                    if trail.id != trails.first?.id { Divider() }
                    TrailRow(model: model, trail: trail, detail: "Kept offline", trailing: model.units.distance(trail.metres)) { onOpen(trail) }
                        .contextMenu {
                            Button("Move to collection", systemImage: "folder") { moving = trail }
                            Divider()
                            Button("Remove from saved", systemImage: "trash", role: .destructive) { pendingRemoval = trail }
                        }
                }
            }
        }
    }
}
