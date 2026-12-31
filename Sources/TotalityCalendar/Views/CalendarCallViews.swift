import SwiftUI
import TotalityCore
import TotalityUI

struct EventCallCard: View {
    let occurrenceID: String
    let roomID: String
    @Environment(\.calendarCalls) private var calls
    @State private var availability: CalendarCallAvailability?
    @State private var busy = false
    @State private var activeLookup: Task<Void, Never>?

    private struct Lookup: Equatable {
        let roomID: String
        let revision: Int?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            switch availability {
            case .eligible(let chat):
                line(chat.handle.isEmpty ? chat.name : "\(chat.name) · @\(chat.handle)", "Encrypted 1:1 call", icon: "phone.fill")
                HeaderPill("Call", isProminent: true, expands: true) { Task { await call() } }
                    .disabled(busy)
            case .unavailable:
                line("Call unavailable", "Only eligible 1:1 chats on this account can start a call.", icon: "lock")
            case .busy:
                line("Call unavailable", "A call is already in progress.", icon: "phone")
            case .failed:
                line("Couldn’t check this call", "Check your connection and try again.", icon: "exclamationmark.triangle")
                HeaderPill("Try again") {
                    activeLookup?.cancel()
                    activeLookup = Task { await check() }
                }
            case nil:
                ProgressView("Checking call…")
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .task(id: Lookup(roomID: roomID, revision: calls?.revision)) {
            activeLookup?.cancel()
            await check()
        }
        .onDisappear { activeLookup?.cancel() }
    }

    private func line(_ title: String, _ detail: String, icon: String) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: icon)
                .font(Typeface.callout)
                .fixedIcon()
                .frame(width: Space.s6, height: Space.s6)
                .neumorphic(.subtle, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.headline)
                Text(detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
        }
    }

    private func check() async {
        availability = nil
        let result = await calls?.check(roomID) ?? .unavailable
        if !Task.isCancelled { availability = result }
    }

    private func call() async {
        guard !busy, let calls else { return }
        busy = true
        defer { busy = false }
        availability = await calls.dial(occurrenceID, roomID)
    }
}

/// Who a linked chat is with, or nil when that can't be said.
extension CalendarCallAvailability {
    var person: String? {
        if case .eligible(let chat) = self { chat.name } else { nil }
    }
}

struct CalendarCallPicker: View {
    let selection: String?
    let onPick: (String?) -> Void
    @Environment(\.calendarCalls) private var calls
    @Environment(\.dismiss) private var dismiss
    @State private var chats: [CalendarCallChat]?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Choose an existing 1:1 chat for a two-person encrypted call. Group chats and channels aren’t supported.")
                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    if failed {
                        Text("Couldn’t load 1:1 chats.").font(Typeface.callout)
                        HeaderPill("Try again") { Task { await load() } }
                    } else if let chats {
                        if chats.isEmpty { Text("No eligible 1:1 chats.").font(Typeface.callout) }
                        else {
                            GlassGroup {
                                ForEach(chats) { chat in
                                    Button { onPick(chat.id) } label: { row(chat) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    } else {
                        ProgressView("Checking 1:1 chats…")
                    }
                    if selection != nil { HeaderPill("Remove call link") { onPick(nil) } }
                }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Backdrop())
            .sheetHeader("Link a 1:1 chat", close: "Cancel", onClose: { dismiss() })
        }
        .tint(Theme.current.accent.color)
        .task(id: calls?.revision) { await load() }
    }

    private func row(_ chat: CalendarCallChat) -> some View {
        HStack(spacing: Space.s3) {
            PersonFace(photo: chat.photo, name: chat.name, diameter: Metric.headerButton)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(chat.name).font(Typeface.headline)
                Text(chat.handle.isEmpty ? "1:1 chat" : "@\(chat.handle) · 1:1 chat")
                    .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
            Spacer()
            Image(systemName: selection == chat.id ? "checkmark.circle.fill" : "circle")
                .accessibilityHidden(true)
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selection == chat.id ? .isSelected : [])
    }

    private func load() async {
        failed = false
        chats = nil
        do {
            let eligible = try await calls?.chats() ?? []
            if !Task.isCancelled { chats = eligible }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
