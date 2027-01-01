import SwiftUI
import TotalityCore

/// Everyone you've blocked, each with Unblock. Social and Messages open the same one.
public struct BlockedPeopleSheet: View {
    private let list: any BlockList
    private let onClose: () -> Void
    @State private var names: [String]?
    @State private var problem: String?
    @State private var lifting: String?

    public init(_ list: any BlockList, onClose: @escaping () -> Void) {
        self.list = list
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                if let problem {
                    ProblemCard(problem, systemImage: "exclamationmark.triangle", detail: "Check your connection, then try again.") {
                        HeaderPill("Try again") { Task { await load() } }
                    }
                }
                if let names {
                    if names.isEmpty, problem == nil { EmptyCard("No one is blocked", systemImage: "hand.raised") }
                    if !names.isEmpty {
                        GlassGroup {
                            ForEach(Array(names.enumerated()), id: \.element) { index, name in
                                if index > 0 { RowLine() }
                                HStack(spacing: Space.s3) {
                                    let email = name.contains("@") && !name.hasPrefix("@")
                                    TileIconSquare(email ? "envelope" : "hand.raised", color: theme.textSecondary.color)
                                    VStack(alignment: .leading, spacing: Space.hairline) {
                                        Text(email ? name : "@\(name)").font(Typeface.tileRow.weight(.semibold)).foregroundStyle(theme.textPrimary.color)
                                            .lineLimit(1)
                                        if !email { Text("Messages, Mail and Social").font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                                    }
                                    Spacer(minLength: 0)
                                    HeaderPill(lifting == name ? "Unblocking…" : "Unblock") { Task { await unblock(name) } }
                                        .disabled(lifting != nil)
                                        .accessibilityLabel("Unblock \(name)")
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                    }
                } else if problem == nil {
                    ProgressView().tint(theme.textSecondary.color).padding(Space.s5)
                }
            }
            .padding(Space.s4)
        }
        .sheetHeader("Blocked", onClose: onClose)
        .presentationDetents([.height(Space.s8 * 3 + Space.s5), .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    private func load() async {
        do {
            names = try await list.names()
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = "Blocked people couldn't load"
        }
    }

    private func unblock(_ name: String) async {
        lifting = name
        defer { lifting = nil }
        do {
            try await list.unblock(name)
            await load()
        } catch {
            problem = "\(name) couldn't be unblocked"
        }
    }
}
